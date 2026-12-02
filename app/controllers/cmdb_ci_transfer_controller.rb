require 'fileutils'
require 'securerandom'
require 'json'

# XLSX export / template / import of CIs of one CI class (subclasses excluded).
class CmdbCiTransferController < ApplicationController
  include CmdbHelper

  XLSX_MIME  = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'.freeze
  MAX_UPLOAD = 5 * 1024 * 1024
  TOKEN_RE   = /\A[a-f0-9]{32}\z/

  before_action :require_login
  before_action :find_ci_class
  before_action :check_view_permission, only: [:export, :template]
  before_action :check_edit_permission, only: [:import_form, :import_upload, :import_confirm, :import_errors]
  helper_method :tx

  def export
    data = HrzcmCiTransfer.new(@ci_class).export_xlsx
    send_data data, filename: "cmdb_#{slug}_#{Date.today}.xlsx", type: XLSX_MIME, disposition: 'attachment'
  end

  def template
    data = HrzcmCiTransfer.new(@ci_class).template_xlsx
    send_data data, filename: "cmdb_#{slug}_import_template.xlsx", type: XLSX_MIME, disposition: 'attachment'
  end

  def import_form
  end

  def import_upload
    file = params[:file]
    unless file.respond_to?(:original_filename) && file.original_filename.to_s.downcase.end_with?('.xlsx')
      flash.now[:error] = tx('Choose an .xlsx file', 'Wybierz plik .xlsx')
      return render(:import_form)
    end
    if file.size > MAX_UPLOAD
      flash.now[:error] = tx('The file is too large (max 5 MB)', 'Plik jest zbyt duży (maks. 5 MB)')
      return render(:import_form)
    end

    cleanup_old_files
    token     = SecureRandom.hex(16)
    xlsx_path = File.join(work_dir, "#{token}.xlsx")
    File.binwrite(xlsx_path, file.read)
    @transfer = HrzcmCiTransfer.new(@ci_class)
    parsed = nil
    begin
      parsed = @transfer.parse_file(xlsx_path)
    rescue StandardError => e
      Rails.logger.error("CMDB import parse error: #{e.class}: #{e.message}")
      flash.now[:error] = tx('Cannot read the file: ', 'Nie można odczytać pliku: ') + e.message
      return render(:import_form)
    ensure
      File.delete(xlsx_path) if File.exist?(xlsx_path)
    end

    unless parsed[:fatal].empty?
      flash.now[:error] = parsed[:fatal].join(' ')
      return render(:import_form)
    end

    @entries  = @transfer.validate_rows(parsed[:rows], parsed[:present_keys])
    @notices  = parsed[:notices]
    @token    = token
    @filename = file.original_filename.to_s
    File.write(json_path(token), JSON.generate({
      'user_id' => User.current.id, 'class_id' => @ci_class.id, 'filename' => @filename,
      'present_keys' => parsed[:present_keys], 'rows' => parsed[:rows]
    }))
    File.write(errors_path(token), JSON.generate({ 'user_id' => User.current.id, 'list' => error_list(@entries) }))
    build_summary
    render :import_preview
  end

  def import_confirm
    token = params[:token].to_s
    return render_404 unless token =~ TOKEN_RE && File.exist?(json_path(token))
    data = JSON.parse(File.read(json_path(token)))
    return deny_access unless data['user_id'] == User.current.id && data['class_id'] == @ci_class.id

    mode = params[:mode].to_s
    if mode == 'abort'
      cleanup_token(token)
      flash[:notice] = tx('Import cancelled', 'Import anulowany')
      return redirect_to('/cmdb')
    end

    @transfer = HrzcmCiTransfer.new(@ci_class)
    entries = @transfer.validate_rows(data['rows'], data['present_keys'])
    if entries.any? { |e| e.errors.any? } && mode != 'skip'
      cleanup_token(token)
      flash[:error] = tx('The data changed since the preview - upload the file again',
                         'Dane zmieniły się od czasu podglądu - wczytaj plik ponownie')
      return redirect_to(ci_class_transfer_import_form_path(ci_class_id: @ci_class.id))
    end

    begin
      @stats = @transfer.apply!(entries, data['filename'])
    rescue StandardError => e
      Rails.logger.error("CMDB import apply error: #{e.class}: #{e.message}")
      flash[:error] = tx('Import failed and was rolled back: ', 'Import nie powiódł się i został wycofany: ') + e.message
      return redirect_to(ci_class_transfer_import_form_path(ci_class_id: @ci_class.id))
    end
    File.delete(json_path(token)) if File.exist?(json_path(token))
    @token = token
    @has_report = @stats[:skipped].to_i > 0 && File.exist?(errors_path(token))
    render :import_result
  end

  def import_errors
    token = params[:token].to_s
    return render_404 unless token =~ TOKEN_RE && File.exist?(errors_path(token))
    data = JSON.parse(File.read(errors_path(token)))
    return deny_access unless data['user_id'] == User.current.id
    bytes = HrzcmCiTransfer.new(@ci_class).errors_xlsx(data['list'])
    send_data bytes, filename: "cmdb_#{slug}_import_errors_#{Date.today}.xlsx", type: XLSX_MIME, disposition: 'attachment'
  end

  private

  def tx(en, pl)
    I18n.locale.to_s == 'pl' ? pl : en
  end

  def find_ci_class
    @ci_class = HrzcmCiClass.find(params[:ci_class_id])
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def check_view_permission
    deny_access unless can_view_cmdb?
  end

  def check_edit_permission
    deny_access unless can_edit_cmdb?
  end

  def slug
    @ci_class.b_key.to_s.gsub(/[^A-Za-z0-9_-]/, '_')
  end

  def work_dir
    dir = Rails.root.join('tmp', 'cmdb_import').to_s
    FileUtils.mkdir_p(dir)
    dir
  end

  def json_path(token)
    File.join(work_dir, "#{token}.json")
  end

  def errors_path(token)
    File.join(work_dir, "#{token}.errors.json")
  end

  def cleanup_token(token)
    [json_path(token), errors_path(token)].each { |f| File.delete(f) if File.exist?(f) }
  end

  def cleanup_old_files
    Dir.glob(File.join(work_dir, '*')).each do |f|
      File.delete(f) if File.mtime(f) < 1.day.ago
    end
  end

  def error_list(entries)
    entries.select { |e| e.errors.any? }.map { |e| [e.line, e.ci_id, e.label, e.errors] }
  end

  def build_summary
    @summary = Hash.new(0)
    @entries.each { |e| @summary[e.errors.any? ? 'error' : e.action] += 1 }
  end
end
