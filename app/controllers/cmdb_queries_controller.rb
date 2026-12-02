require 'csv'

class CmdbQueriesController < ApplicationController
  include CmdbHelper

  before_action :require_login
  before_action :check_view_permission
  before_action :find_query, only: [:show, :edit, :update, :destroy, :results]

  def index
    @public_queries = HrzcmQuery.visible_public_for(User.current).order(:name)
    @my_queries     = HrzcmQuery.where(user_id: User.current.id, is_public: false).order(:name)

    if params[:query_id].present?
      begin
        @active_query = HrzcmQuery.find(params[:query_id])
        unless @active_query.visible_to?(User.current)
          @active_query = nil
        end
      rescue ActiveRecord::RecordNotFound
        @active_query = nil
      end
    else
      @active_query = @public_queries.find_by(name: 'Wszystkie elementy CMDB') ||
                      @public_queries.first
    end

    load_query_results if @active_query
  end

  def new
    @query = HrzcmQuery.new(entity_type: params[:entity_type] || 'ci', sort_direction: 'asc')
  end

  def create
    @query = HrzcmQuery.new(query_params)
    @query.user_id = @query.created_by = @query.updated_by = User.current.id

    if @query.save
      flash[:notice] = l('hrz_cmdb.queries.created')
      redirect_to results_cmdb_query_path(@query)
    else
      render :new
    end
  end

  def show
    redirect_to results_cmdb_query_path(@query)
  end

  def edit
  end

  def update
    @query.updated_by = User.current.id
    if @query.update(query_params)
      flash[:notice] = l('hrz_cmdb.queries.updated')
      redirect_to results_cmdb_query_path(@query)
    else
      render :edit
    end
  end

  def destroy
    @query.destroy
    flash[:notice] = l('hrz_cmdb.queries.deleted')
    redirect_to cmdb_queries_path
  end

  def results
    if params[:sort].present? && @query.valid_field?(params[:sort])
      @query.sort_column    = params[:sort]
      @query.sort_direction = params[:direction] == 'desc' ? 'desc' : 'asc'
    end
    @per_page    = per_page_option
    scope        = @query.results_scope
    @entry_count = scope.count
    @entry_pages = Redmine::Pagination::Paginator.new(@entry_count, @per_page, params[:page])
    @entries     = scope.offset(@entry_pages.offset).limit(@per_page)

    respond_to do |format|
      format.html
      format.csv { (params[:report].present? && @query.entity_type == 'ci') ? send_report_csv(scope) : send_query_csv(scope) }
    end
  end


  def load_query_results
    if params[:sort].present? && @active_query.valid_field?(params[:sort])
      @active_query.sort_column    = params[:sort]
      @active_query.sort_direction = params[:direction] == 'desc' ? 'desc' : 'asc'
    end
    @per_page    = per_page_option
    scope        = @active_query.results_scope
    @entry_count = scope.count
    @entry_pages = Redmine::Pagination::Paginator.new(@entry_count, @per_page, params[:page])
    @entries     = scope.offset(@entry_pages.offset).limit(@per_page)
  end

  def cf_columns
    ci_class_id = params[:ci_class_id].presence
    if params[:with_base].present?
      ci_class = ci_class_id ? HrzcmCiClass.find_by(id: ci_class_id) : nil
      defs = ci_class ? ci_class.inherited_custom_field_defs.to_a : HrzcmCiCustomFieldDef.all.to_a
      cf = defs.uniq(&:b_key).map do |fd|
        lbl = cf_def_label(fd)
        lbl = "#{lbl} (#{HrzcmCiClass.find_by(id: fd.j_ci_class_id)&.b_name_abbr})" unless ci_class
        { key: "#{HrzcmQuery::CF_PREFIX}#{fd.b_key}", label: lbl }
      end
      hide = []
      if ci_class
        hide << 'b_producer'   if ci_class.respond_to?(:show_bproducer)  && ci_class.show_bproducer == false
        hide << 'b_model'      if ci_class.respond_to?(:show_bmodel)     && ci_class.show_bmodel == false
        hide << 'b_tag_serial' if ci_class.respond_to?(:show_btagserial) && ci_class.show_btagserial == false
      end
      return render json: { cf: cf, hide: hide, class_selected: ci_class.present? }
    end
    cols = HrzcmQuery.cf_columns_for(ci_class_id).map do |col_key, label, _cid, _fid|
      { key: col_key, label: label }
    end
    render json: cols
  end

  def preview
    @query = HrzcmQuery.new(query_params_for_preview)
    @query.user_id = User.current.id
    scope        = @query.results_scope
    @entry_count = scope.count
    @entries     = scope.limit(10)
    render partial: 'cmdb_queries/preview_results',
           locals: { query: @query, entries: @entries, entry_count: @entry_count }
  rescue => e
    render plain: "<div class='error'>Blad podgladu: #{ERB::Util.html_escape(e.message)}</div>",
           status: :unprocessable_entity
  end

  private

  def query_params_for_preview
    params.require(:hrzcm_query).permit(
      :name, :description, :is_public, :entity_type,
      :sort_column, :sort_direction, :filters, :columns, :report_options
    )
  end


  def find_query
    @query = HrzcmQuery.find(params[:id])
    if %w[edit update destroy].include?(action_name) &&
       !(@query.user_id == User.current.id || User.current.admin?)
      return deny_access
    end
    unless @query.visible_to?(User.current)
      deny_access
    end
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def query_params
    params.require(:hrzcm_query).permit(
      :name, :description, :is_public, :entity_type,
      :sort_column, :sort_direction, :filters, :columns, :report_options
    )
  end

  def check_view_permission
    deny_access unless can_view_cmdb?
  end

  def send_query_csv(scope)
    cols = @query.columns_data

    csv_str = CSV.generate(encoding: 'UTF-8') do |csv|
      csv << cols.map { |c| query_column_label(c) }
      scope.each do |rec|
        csv << cols.map { |c| format_query_cell(rec, c) }
      end
    end

    send_data "\xEF\xBB\xBF" + csv_str,
      filename: "cmdb_#{@query.entity_type}_#{Date.today}.csv",
      type: 'text/csv; charset=utf-8',
      disposition: 'attachment'
  end

  def send_report_csv(scope)
    req  = params.slice(:depth, :direction, :issues, :issue_format, :relation_types)
                 .permit(:depth, :direction, :issues, :issue_format, relation_types: []).to_h
    opts = HrzcmReportBuilder.normalize(@query.report_options_data.merge(req))
    headers, rows = HrzcmReportBuilder.new(
      @query, scope, opts,
      cell:  method(:format_query_cell),
      label: ->(c) { (query_column_label(c) rescue c) }
    ).build
    csv_str = CSV.generate(encoding: 'UTF-8') do |csv|
      csv << headers
      rows.each { |r| csv << r }
    end
    send_data "\xEF\xBB\xBF" + csv_str,
      filename: "cmdb_report_#{@query.entity_type}_#{Date.today}.csv",
      type: 'text/csv; charset=utf-8',
      disposition: 'attachment'
  rescue HrzcmReportBuilder::TooManyRows
    flash[:error] = (I18n.locale.to_s == 'pl' ? "Raport przekracza #{HrzcmReportBuilder::MAX_ROWS} wierszy - zmniejsz glebokosc lub dodaj filtry." : "Report exceeds #{HrzcmReportBuilder::MAX_ROWS} rows - reduce depth or add filters.")
    redirect_to results_cmdb_query_path(@query)
  end

  def format_query_cell(record, column)
    if column.to_s.start_with?('cf_')
      fd = HrzcmCiCustomFieldDef.find_by(b_key: column.to_s.sub('cf_', ''))
      return '' unless fd
      return HrzcmCiCustomFieldValue.find_by(j_ci_id: record.id, j_field_def_id: fd.id)&.display_value.to_s
    end
    val = record.respond_to?(column) ? record.send(column) : nil
    case column
    when 'j_ci_class_id'    then HrzcmCiClass.find_by(id: val)&.b_name_full.to_s
    when 'j_location_id'    then HrzcmLocation.find_by(id: val)&.b_name_full.to_s
    when 'j_status_id'      then HrzcmLifecycleStatus.find_by(id: val)&.b_name_full.to_s
    when 'j_type_id'        then HrzcmLocatHier.find_by(id: val)&.b_name_abbr.to_s
    when 'j_part_of1_id'    then HrzcmLocation.find_by(id: val)&.b_name_full.to_s
    when 'j_subclass_of_id' then HrzcmCiClass.find_by(id: val)&.b_name_full.to_s
    when 'created_on', 'updated_on' then val&.strftime('%Y-%m-%d %H:%M').to_s
    else val.to_s
    end
  end
end
