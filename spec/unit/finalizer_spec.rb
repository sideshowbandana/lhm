require File.expand_path(File.dirname(__FILE__)) + '/unit_helper'

require 'lhm/table'
require 'lhm/migration'
require 'lhm/finalizer'

describe Lhm::Finalizer do
  include UnitHelper

  before(:each) do
    @origin      = Lhm::Table.new('users')
    @destination = Lhm::Table.new('lhmn_users')
    @connection  = mock()
    @connection.stubs(:select_one).returns({ 'Value' => '50' })
    @connection.stubs(:execute)

    Lhm::Table.stubs(:parse).with('users', @connection).returns(@origin)
    Lhm::Table.stubs(:parse).with('lhmn_users', @connection).returns(@destination)
  end

  describe 'validation' do
    it 'should raise when destination table does not exist' do
      @connection.stubs(:data_source_exists?).with('lhmn_users').returns(false)

      error = assert_raises(Lhm::Error) do
        Lhm::Finalizer.new(:users, @connection, atomic_switch: true).run
      end

      assert_match(/lhmn_users/, error.message)
      assert_match(/does not exist/, error.message)
    end

    it 'should raise when triggers do not exist' do
      @connection.stubs(:data_source_exists?).with('lhmn_users').returns(true)
      @connection.stubs(:select_values).with(regexp_matches(/SHOW TRIGGERS/)).returns([])

      @origin.columns['id'] = { type: 'int(11)' }
      @destination.columns['id'] = { type: 'int(11)' }

      error = assert_raises(Lhm::Error) do
        Lhm::Finalizer.new(:users, @connection, atomic_switch: true).run
      end

      assert_match(/triggers do not exist/, error.message)
      assert_match(/Cannot safely finalize/, error.message)
    end
  end

  describe 'switcher selection' do
    before(:each) do
      @origin.columns['id'] = { type: 'int(11)' }
      @destination.columns['id'] = { type: 'int(11)' }

      @connection.stubs(:data_source_exists?).with('lhmn_users').returns(true)
      @connection.stubs(:select_values).with(regexp_matches(/SHOW TRIGGERS/)).returns(
        ['lhmt_del_users', 'lhmt_ins_users', 'lhmt_upd_users']
      )
    end

    it 'should use AtomicSwitcher when atomic_switch is true' do
      Lhm::AtomicSwitcher.any_instance.expects(:run)
      Lhm::LockedSwitcher.any_instance.expects(:run).never

      Lhm::Finalizer.new(:users, @connection, atomic_switch: true).run
    end

    it 'should use LockedSwitcher when atomic_switch is false' do
      Lhm::LockedSwitcher.any_instance.expects(:run)
      Lhm::AtomicSwitcher.any_instance.expects(:run).never

      Lhm::Finalizer.new(:users, @connection, atomic_switch: false).run
    end
  end
end
