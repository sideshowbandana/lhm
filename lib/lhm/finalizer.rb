require 'lhm/atomic_switcher'
require 'lhm/entangler'
require 'lhm/locked_switcher'
require 'lhm/migration'
require 'lhm/sql_helper'
require 'lhm/table'

module Lhm
  # Finalizes a previously deferred migration by verifying that the destination
  # table and triggers are still in place, performing the atomic table switch,
  # and dropping the triggers.
  #
  # This is the second phase of a two-phase migration initiated via
  # Lhm.change_table(..., defer_finalization: true).
  class Finalizer
    include SqlHelper

    LOCK_WAIT_TIMEOUT_DELTA = Invoker::LOCK_WAIT_TIMEOUT_DELTA
    INNODB_LOCK_WAIT_TIMEOUT_MAX = Invoker::INNODB_LOCK_WAIT_TIMEOUT_MAX
    LOCK_WAIT_TIMEOUT_MAX = Invoker::LOCK_WAIT_TIMEOUT_MAX

    attr_reader :connection

    def initialize(table_name, connection, options = {})
      @connection = connection
      @table_name = table_name.to_s
      @options = options
      normalize_atomic_switch
    end

    def run
      set_session_lock_wait_timeouts

      origin = Table.parse(@table_name, @connection)
      destination_name = origin.destination_name

      unless @connection.data_source_exists?(destination_name)
        raise Error, "Destination table #{destination_name} does not exist. " \
          "No pending deferred migration found for #{@table_name}."
      end

      destination = Table.parse(destination_name, @connection)
      migration = Migration.new(origin, destination)
      entangler = Entangler.new(migration, @connection)

      unless triggers_exist?(entangler)
        raise Error, "Required triggers do not exist on #{@table_name}. " \
          "The data in #{destination_name} may be stale. Cannot safely finalize."
      end

      Lhm.logger.info("Finalizing deferred migration for table=#{@table_name}")

      if @options[:atomic_switch]
        AtomicSwitcher.new(migration, @connection).run
      else
        LockedSwitcher.new(migration, @connection).run
      end

      entangler.after
      Lhm.logger.info("Finalization complete for table=#{@table_name}")
    end

    private

    def triggers_exist?(entangler)
      triggers = @connection.select_values("SHOW TRIGGERS LIKE '%#{@table_name}'").select { |name| name =~ /^lhmt/ }
      triggers.sort == entangler.expected_triggers.sort
    end

    def set_session_lock_wait_timeouts
      global_innodb_lock_wait_timeout = @connection.select_one("SHOW GLOBAL VARIABLES LIKE 'innodb_lock_wait_timeout'")
      global_lock_wait_timeout = @connection.select_one("SHOW GLOBAL VARIABLES LIKE 'lock_wait_timeout'")

      if global_innodb_lock_wait_timeout
        desired_innodb_lock_wait_timeout = global_innodb_lock_wait_timeout['Value'].to_i + LOCK_WAIT_TIMEOUT_DELTA
        if desired_innodb_lock_wait_timeout <= INNODB_LOCK_WAIT_TIMEOUT_MAX
          @connection.execute("SET SESSION innodb_lock_wait_timeout=#{desired_innodb_lock_wait_timeout}")
        end
      end

      if global_lock_wait_timeout
        desired_lock_wait_timeout = global_lock_wait_timeout['Value'].to_i + LOCK_WAIT_TIMEOUT_DELTA
        if desired_lock_wait_timeout <= LOCK_WAIT_TIMEOUT_MAX
          @connection.execute("SET SESSION lock_wait_timeout=#{desired_lock_wait_timeout}")
        end
      end
    end

    def normalize_atomic_switch
      unless @options.include?(:atomic_switch)
        if supports_atomic_switch?
          @options[:atomic_switch] = true
        else
          raise Error.new(
            "Using mysql #{version_string}. You must explicitly set " \
            'options[:atomic_switch] (re SqlHelper#supports_atomic_switch?)')
        end
      end
    end
  end
end
