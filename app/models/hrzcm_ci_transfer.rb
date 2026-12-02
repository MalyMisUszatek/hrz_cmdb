# CI import/export (XLSX) for a single CI class (subclasses are excluded).
require 'rubyXL'
begin
  require 'rubyXL/convenience_methods'
rescue LoadError
  nil
end

class HrzcmCiTransfer
  MAX_ROWS   = 5000
  BASE_KEYS  = %w[b_name_full b_name_abbr location status b_producer b_model b_tag_serial b_url_doc b_comment].freeze
  FLAG_KEYS  = {
    'b_producer' => :show_bproducer, 'b_model' => :show_bmodel,
    'b_tag_serial' => :show_btagserial, 'b_url_doc' => :show_burldoc
  }.freeze
  BASE_ATTRS = %w[b_name_full b_name_abbr b_comment b_url_doc b_producer b_model b_tag_serial j_location_id j_status_id].freeze
  MAX_LEN    = { 'b_name_full' => 120, 'b_name_abbr' => 50, 'b_producer' => 100, 'b_model' => 100,
                 'b_tag_serial' => 40, 'b_url_doc' => 1500, 'b_comment' => 10_000 }.freeze

  Column = Struct.new(:key, :label, :kind, :fd)
  Entry  = Struct.new(:line, :action, :ci_id, :label, :attrs, :cf, :errors, :changes, keyword_init: true)

  include HrzcmCiTransferImport

  attr_reader :ci_class

  def initialize(ci_class)
    @ci_class = ci_class
  end

  def pl?
    I18n.locale.to_s == 'pl'
  end

  def tx(en, pl)
    pl? ? pl : en
  end

  def flag_on?(key)
    flag = FLAG_KEYS[key]
    return true unless flag
    @ci_class.respond_to?(flag) ? @ci_class.public_send(flag) != false : true
  end

  def base_label(key)
    case key
    when 'location' then I18n.t('hrz_cmdb.fields.j_location_id', default: tx('Location', 'Lokalizacja'))
    when 'status'   then I18n.t('hrz_cmdb.fields.j_status_id', default: 'Status')
    else I18n.t("hrz_cmdb.fields.#{key}", default: key)
    end
  end

  def columns
    @columns ||= begin
      cols = [Column.new('id', 'ID', :id, nil)]
      BASE_KEYS.each do |k|
        next unless flag_on?(k)
        kind = %w[location status].include?(k) ? :fk : :text
        cols << Column.new(k, base_label(k), kind, nil)
      end
      @ci_class.inherited_custom_field_defs.each do |fd|
        cols << Column.new("cf:#{fd.b_key}", fd.b_name.to_s, :cf, fd)
      end
      cols
    end
  end

  def header_text(col)
    col.key == 'id' ? 'ID [id]' : "#{col.label} [#{col.key}]"
  end

  def disabled_keys
    BASE_KEYS.reject { |k| flag_on?(k) }
  end

  def dict_name(rec)
    return '' unless rec
    rec.b_name_full.presence || rec.b_name_abbr.presence || rec.b_key.to_s
  end

  def ci_name(ci)
    ci.b_name_abbr.presence || ci.b_name_full.to_s
  end

  def rel_label(type)
    I18n.t("hrz_cmdb.ci_relations.types.#{type}", default: type.to_s)
  end

  def assignee_name(issue)
    u = issue.assigned_to
    return tx('Unassigned', 'Nieprzypisane') unless u
    u.is_a?(User) ? "#{u.firstname} #{u.lastname}" : u.to_s
  end

  def cf_export(fd, raw)
    return '' if raw.blank?
    case fd.field_type
    when 'bool'
      %w[1 true].include?(raw.to_s) ? tx('Yes', 'Tak') : tx('No', 'Nie')
    when 'user'
      @user_cache ||= {}
      @user_cache[raw] ||= (User.find_by(id: raw.to_i)&.login || raw.to_s)
    else
      raw.to_s
    end
  end

  def export_value(ci, col, vals)
    case col.kind
    when :id   then ci.id
    when :fk   then col.key == 'location' ? dict_name(ci.location) : dict_name(ci.lifecycle_status)
    when :text then ci[col.key].to_s
    else cf_export(col.fd, vals[col.fd.id]&.value)
    end
  end

  def write_header(ws, headers)
    headers.each_with_index do |h, c|
      ws.add_cell(0, c, h.to_s)
      begin
        ws[0][c].change_font_bold(true)
        ws[0][c].change_fill('D9E1F2')
        ws.change_column_width(c, [[h.to_s.length + 4, 14].max, 45].min)
      rescue NoMethodError
        nil
      end
    end
  end

  def workbook_bytes(wb)
    io = wb.stream
    io.respond_to?(:string) ? io.string : io.read
  end

  def export_xlsx
    cis = HrzcmCi.where(j_ci_class_id: @ci_class.id).includes(:location, :lifecycle_status).order(:b_name_abbr, :id).to_a
    ids = cis.map(&:id)
    cfv = HrzcmCiCustomFieldValue.where(j_ci_id: ids).group_by(&:j_ci_id)
    wb  = RubyXL::Workbook.new
    ws  = wb[0]
    ws.sheet_name = 'CI'
    write_header(ws, columns.map { |c| header_text(c) })
    cis.each_with_index do |ci, i|
      vals = cfv[ci.id].to_a.index_by(&:j_field_def_id)
      columns.each_with_index do |col, c|
        v = export_value(ci, col, vals)
        ws.add_cell(i + 1, c, v) unless v.to_s.empty?
      end
    end
    export_relations(wb, cis)
    export_issues(wb, cis, cfv)
    workbook_bytes(wb)
  end

  def export_relations(wb, cis)
    ids = cis.map(&:id)
    rs  = wb.add_worksheet(tx('Relations', 'Relacje'))
    write_header(rs, ['ID', 'CI', tx('Direction', 'Kierunek'), tx('Relation type', 'Typ relacji'),
                      tx('Related CI ID', 'ID powiązanego CI'), tx('Related CI', 'Powiązane CI'),
                      tx('Related CI class', 'Klasa powiązanego CI')])
    by_id = cis.index_by(&:id)
    rels  = HrzcmCiRelation.where(source_ci_id: ids).or(HrzcmCiRelation.where(target_ci_id: ids))
                           .includes(source_ci: :ci_class, target_ci: :ci_class)
    row = 1
    rels.each do |r|
      src = r.source_ci
      tgt = r.target_ci
      next unless src && tgt
      if by_id[src.id]
        [src.id, ci_name(src), tx('outgoing', 'wychodząca'), rel_label(r.relation_type),
         tgt.id, ci_name(tgt), tgt.ci_class&.b_name_abbr.to_s].each_with_index { |v, c| rs.add_cell(row, c, v) }
        row += 1
      end
      if by_id[tgt.id]
        inv = HrzcmCiRelation.new(relation_type: r.relation_type).inverse_type || r.relation_type
        [tgt.id, ci_name(tgt), tx('incoming', 'przychodząca'), rel_label(inv),
         src.id, ci_name(src), src.ci_class&.b_name_abbr.to_s].each_with_index { |v, c| rs.add_cell(row, c, v) }
        row += 1
      end
    end
  end

  def export_issues(wb, cis, cfv)
    ws = wb.add_worksheet(tx('Issues', 'Zgłoszenia'))
    write_header(ws, ['ID', 'CI', tx('Source', 'Źródło'), tx('Issue #', 'Nr zgłoszenia'),
                      tx('Subject', 'Temat'), 'Status', tx('Assignee', 'Osoba przypisana')])
    pairs = []
    HrzcmCiIssue.where(ci_id: cis.map(&:id)).pluck(:ci_id, :issue_id).each do |cid, iid|
      pairs << [cid, tx('CI link', 'Powiązanie CI'), iid]
    end
    issue_fds = columns.select { |c| c.kind == :cf && c.fd.field_type == 'issue_ref' }.map(&:fd)
    cis.each do |ci|
      vals = cfv[ci.id].to_a.index_by(&:j_field_def_id)
      issue_fds.each do |fd|
        n = vals[fd.id]&.value.to_i
        pairs << [ci.id, "CF: #{fd.b_name}", n] if n > 0
      end
    end
    issues = Issue.where(id: pairs.map(&:last).uniq).includes(:assigned_to, :status).index_by(&:id)
    by_id  = cis.index_by(&:id)
    pairs.each_with_index do |(cid, src, iid), i|
      iss = issues[iid]
      row = [cid, ci_name(by_id[cid]), src, iid,
             iss ? iss.subject.to_s : tx('(not found)', '(nie znaleziono)'),
             iss ? iss.status&.name.to_s : '', iss ? assignee_name(iss) : '']
      row.each_with_index { |v, c| ws.add_cell(i + 1, c, v) }
    end
  end

  def describe(col)
    case col.kind
    when :id
      ['ID', '', tx('Empty = create a new CI; ID from an export = update that CI',
                    'Puste = nowe CI; ID z eksportu = aktualizacja tego CI')]
    when :fk
      [tx('Name from dictionary', 'Nazwa ze słownika'), '',
       tx("Exact name, see sheet 'Dictionaries'", "Dokładna nazwa, zob. arkusz 'Słowniki'")]
    when :text
      req = %w[b_name_full b_name_abbr].include?(col.key) ? tx('one of two names', 'jedna z dwóch nazw') : ''
      [tx('Text', 'Tekst'), req, format(tx('Max %d characters', 'Maks. %d znaków'), MAX_LEN[col.key].to_i)]
    else
      fd  = col.fd
      req = fd.is_required ? tx('YES', 'TAK') : ''
      allowed =
        case fd.field_type
        when 'text'      then tx('Free text', 'Dowolny tekst')
        when 'integer'   then tx('Whole number', 'Liczba całkowita')
        when 'float'     then tx('Number (dot or comma)', 'Liczba (kropka lub przecinek)')
        when 'date'      then tx('Date YYYY-MM-DD', 'Data RRRR-MM-DD')
        when 'bool'      then tx('Yes / No (also 1 / 0)', 'Tak / Nie (także 1 / 0)')
        when 'list'      then fd.list_options.join(' | ')
        when 'user'      then tx('Redmine user login', 'Login użytkownika Redmine')
        when 'issue_ref' then tx('Issue number, e.g. 12345', 'Numer zgłoszenia, np. 12345')
        else ''
        end
      [fd.field_type_label.to_s, req, allowed]
    end
  end

  def template_xlsx
    wb = RubyXL::Workbook.new
    ws = wb[0]
    ws.sheet_name = 'Import'
    write_header(ws, columns.map { |c| header_text(c) })

    ds = wb.add_worksheet(tx('Field description', 'Opis pól'))
    write_header(ds, [tx('Column header', 'Nagłówek kolumny'), tx('Key', 'Klucz'), tx('Type', 'Typ'),
                      tx('Required', 'Wymagane'), tx('Allowed values / format', 'Dozwolone wartości / format')])
    columns.each_with_index do |col, i|
      t, req, allowed = describe(col)
      [header_text(col), col.key, t, req, allowed].each_with_index { |v, c| ds.add_cell(i + 1, c, v.to_s) }
    end

    dict = wb.add_worksheet(tx('Dictionaries', 'Słowniki'))
    write_header(dict, [tx('Locations', 'Lokalizacje'), 'Status'])
    HrzcmLocation.all.map { |l| dict_name(l) }.reject(&:empty?).uniq.sort_by(&:downcase)
                 .each_with_index { |n, i| dict.add_cell(i + 1, 0, n) }
    HrzcmLifecycleStatus.all.map { |s| dict_name(s) }.reject(&:empty?).uniq.sort_by(&:downcase)
                        .each_with_index { |n, i| dict.add_cell(i + 1, 1, n) }

    ins = wb.add_worksheet(tx('Instructions', 'Instrukcja'))
    [
      format(tx('Class: %s (subclasses are not included)', 'Klasa: %s (podklasy nie są uwzględniane)'), @ci_class.to_s),
      tx("Fill in the 'Import' sheet. Do not change the keys in square brackets in the header row.",
         "Wypełnij arkusz 'Import'. Nie zmieniaj kluczy w nawiasach kwadratowych w nagłówkach."),
      tx('Empty ID = new CI. ID from an export = update of an existing CI of this class.',
         'Puste ID = nowe CI. ID z eksportu = aktualizacja istniejącego CI tej klasy.'),
      tx('Empty cells never overwrite existing values.', 'Puste komórki nigdy nie nadpisują istniejących wartości.'),
      tx('At least one name (full or abbreviated) is required; names must be unique within the class.',
         'Wymagana jest co najmniej jedna nazwa (pełna lub skrócona); nazwy muszą być unikalne w klasie.'),
      tx("Allowed values and formats: sheet 'Field description'; locations and statuses: sheet 'Dictionaries'.",
         "Dozwolone wartości i formaty: arkusz 'Opis pól'; lokalizacje i statusy: arkusz 'Słowniki'."),
      tx('Relations and issues are not imported.', 'Relacje i zgłoszenia nie są importowane.')
    ].each_with_index { |line, i| ins.add_cell(i, 0, line) }
    workbook_bytes(wb)
  end

  def errors_xlsx(list)
    wb = RubyXL::Workbook.new
    ws = wb[0]
    ws.sheet_name = tx('Errors', 'Błędy')
    write_header(ws, [tx('Row', 'Wiersz'), 'ID', tx('Name', 'Nazwa'), tx('Errors', 'Błędy')])
    list.each_with_index do |(line, ci_id, label, errs), i|
      [line, ci_id.to_s, label.to_s, Array(errs).join('; ')].each_with_index { |v, c| ws.add_cell(i + 1, c, v) }
    end
    workbook_bytes(wb)
  end

  def cell_text(v)
    case v
    when nil then ''
    when Float then v == v.to_i ? v.to_i.to_s : v.to_s
    when Integer then v.to_s
    when DateTime, Time then v.to_date.iso8601
    when Date then v.iso8601
    else v.to_s.strip
    end
  end

  def parse_file(path)
    wb = RubyXL::Parser.parse(path)
    ws = wb['Import'] || wb['CI'] || wb[0]
    fatal   = []
    notices = []
    unless ws
      return { fatal: [tx('No worksheet found', 'Nie znaleziono arkusza')], notices: notices, present_keys: [], rows: [] }
    end

    grid = []
    ws.sheet_data.rows.each_with_index do |row, ri|
      next unless row
      vals = row.cells.map { |c| c ? cell_text(c.value) : '' }
      next if vals.all? { |v| v.to_s.strip.empty? }
      grid << [ri + 1, vals]
    end
    if grid.empty?
      return { fatal: [tx('The file is empty', 'Plik jest pusty')], notices: notices, present_keys: [], rows: [] }
    end

    _hline, header = grid.shift
    label_map = {}
    columns.each do |c|
      label_map[c.label.to_s.downcase] = c.key
      label_map[header_text(c).downcase] = c.key
    end
    valid_keys = columns.map(&:key)
    keymap  = {}
    unknown = []
    header.each_with_index do |h, idx|
      h = h.to_s.strip
      next if h.empty?
      key = h =~ /\[([^\[\]]+)\]\s*\z/ ? Regexp.last_match(1).strip.downcase : label_map[h.downcase]
      if key && valid_keys.include?(key)
        if keymap.value?(key)
          fatal << format(tx("Duplicate column: '%s'", "Zdublowana kolumna: '%s'"), h)
        else
          keymap[idx] = key
        end
      elsif key && disabled_keys.include?(key)
        notices << format(tx("Column '%s' is hidden for this class and was ignored",
                             "Kolumna '%s' jest ukryta dla tej klasy i została pominięta"), h)
      else
        unknown << h
      end
    end
    unless unknown.empty?
      fatal << format(tx('Unknown columns: %s. Use the downloaded template.',
                         'Nieznane kolumny: %s. Użyj pobranego wzoru importu.'), unknown.join(', '))
    end
    fatal << tx('No data rows', 'Brak wierszy z danymi') if grid.empty?
    if grid.size > MAX_ROWS
      fatal << format(tx('Too many rows (max %d)', 'Zbyt wiele wierszy (maks. %d)'), MAX_ROWS)
    end

    rows = grid.map do |line, vals|
      h = {}
      keymap.each { |idx, key| h[key] = vals[idx].to_s }
      [line, h]
    end
    { fatal: fatal, notices: notices, present_keys: keymap.values, rows: rows }
  end
end
