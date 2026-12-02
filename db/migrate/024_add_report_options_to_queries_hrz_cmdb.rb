class AddReportOptionsToQueriesHrzCmdb < ActiveRecord::Migration[7.2]
  def up
    unless column_exists?(:hrzcm_queries, :report_options)
      add_column :hrzcm_queries, :report_options, :text
    end
  end

  def down
    remove_column :hrzcm_queries, :report_options if column_exists?(:hrzcm_queries, :report_options)
  end
end
