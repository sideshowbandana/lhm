require File.expand_path(File.dirname(__FILE__)) + '/integration_helper'

describe Lhm, 'deferred finalization' do
  include IntegrationHelper

  before(:each) { connect_master!; Lhm.cleanup(true) }

  describe 'change_table with defer_finalization' do
    before(:each) do
      table_create(:users)
      10.times { |n| execute("insert into users set reference = '#{n}'") }
    end

    it 'should copy data and leave triggers in place' do
      Lhm.change_table(:users, atomic_switch: false, defer_finalization: true) do |t|
        t.add_column(:logins, "INT(12) DEFAULT '0'")
      end

      all_tables = Lhm.connection.select_values('show tables')
      assert all_tables.include?('lhmn_users'), 'destination table should still exist'
      assert all_tables.include?('users'), 'origin table should still exist'

      triggers = Lhm.connection.select_values("show triggers like '%users'")
                   .select { |name| name =~ /^lhmt/ }
      assert_equal 3, triggers.length, 'all 3 triggers should remain active'

      value(count_all(:users)).must_equal(10)
      value(count_all(:lhmn_users)).must_equal(10)
    end

    it 'should keep destination in sync via triggers after copy' do
      Lhm.change_table(:users, atomic_switch: false, defer_finalization: true) do |t|
        t.add_column(:logins, "INT(12) DEFAULT '0'")
      end

      execute("insert into users set reference = '100'")
      execute("insert into users set reference = '101'")
      execute("delete from users where reference = '0'")

      value(count_all(:users)).must_equal(11)
      value(count_all(:lhmn_users)).must_equal(11)
    end
  end

  describe 'finalize_table' do
    before(:each) do
      table_create(:users)
      10.times { |n| execute("insert into users set reference = '#{n}'") }
    end

    it 'should complete the deferred migration' do
      Lhm.change_table(:users, atomic_switch: false, defer_finalization: true) do |t|
        t.add_column(:logins, "INT(12) DEFAULT '0'")
      end

      Lhm.finalize_table(:users, atomic_switch: false)

      replica do
        value(table_read(:users).columns['logins']).wont_be_nil
        value(count_all(:users)).must_equal(10)
      end

      triggers = Lhm.connection.select_values("show triggers like '%users'")
                   .select { |name| name =~ /^lhmt/ }
      assert_equal 0, triggers.length, 'triggers should be cleaned up'

      all_tables = Lhm.connection.select_values('show tables')
      refute all_tables.include?('lhmn_users'), 'destination table should be gone'
    end

    it 'should preserve rows inserted between copy and finalize' do
      Lhm.change_table(:users, atomic_switch: false, defer_finalization: true) do |t|
        t.add_column(:logins, "INT(12) DEFAULT '0'")
      end

      5.times { |n| execute("insert into users set reference = '#{100 + n}'") }

      Lhm.finalize_table(:users, atomic_switch: false)

      replica do
        value(count_all(:users)).must_equal(15)
      end
    end

    it 'should raise when no pending migration exists' do
      error = assert_raises(Lhm::Error) do
        Lhm.finalize_table(:users, atomic_switch: false)
      end

      assert_match(/does not exist/, error.message)
    end

    it 'should raise when triggers have been dropped' do
      Lhm.change_table(:users, atomic_switch: false, defer_finalization: true) do |t|
        t.add_column(:logins, "INT(12) DEFAULT '0'")
      end

      Lhm.connection.execute("drop trigger if exists lhmt_ins_users")
      Lhm.connection.execute("drop trigger if exists lhmt_upd_users")
      Lhm.connection.execute("drop trigger if exists lhmt_del_users")

      error = assert_raises(Lhm::Error) do
        Lhm.finalize_table(:users, atomic_switch: false)
      end

      assert_match(/triggers do not exist/, error.message)
    end
  end
end
