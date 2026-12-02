# Validation and saving part of the CI XLSX import (included in HrzcmCiTransfer).
module HrzcmCiTransferImport
  BOOL_TRUE  = %w[1 true yes y tak t].freeze
  BOOL_FALSE = %w[0 false no n nie f].freeze

  def name_key(abbr, full)
    v = abbr.to_s.strip.presence || full.to_s.strip.presence
    v && v.downcase
  end

  def loc_index
    @loc_index ||= build_index(HrzcmLocation.all) { |l| [l.b_name_full, l.b_name_abbr] }
  end

  def status_index
    @status_index ||= build_index(HrzcmLifecycleStatus.all) { |s| [s.b_name_full, s.b_name_abbr, s.b_key] }
  end

  def build_index(scope)
    idx = Hash.new { |h, k| h[k] = [] }
    scope.each do |rec|
      names = yield(rec).map { |n| n.to_s.strip.downcase }.reject(&:empty?).uniq
      names.each { |n| idx[n] << rec }
    end
    idx
  end

  def resolve(index, value, what)
    recs = index.fetch(value.downcase, []).uniq(&:id)
    return [recs.first, nil] if recs.size == 1
    msg = recs.empty? ? tx("Unknown %s: '%s'", "Nieznana wartość %s: '%s'") : tx("Ambiguous %s: '%s'", "Niejednoznaczna wartość %s: '%s'")
    [nil, format(msg, what, value)]
  end

  def parse_cf(fd, s)
    case fd.field_type
    when 'text'
      [s, nil]
    when 'integer'
      if s =~ /\A[+-]?\d+\z/
        [s.to_i.to_s, nil]
      else
        [nil, format(tx("'%s' is not a whole number", "'%s' nie jest liczbą całkowitą"), s)]
      end
    when 'float'
      x = s.tr(',', '.')
      if x =~ /\A[+-]?\d+(\.\d+)?\z/
        [x, nil]
      else
        [nil, format(tx("'%s' is not a number", "'%s' nie jest liczbą"), s)]
      end
    when 'date'
      d = nil
      begin
        if s =~ /\A\d{4}-\d{1,2}-\d{1,2}\z/
          d = Date.strptime(s, '%Y-%m-%d')
        elsif s =~ /\A\d{1,2}[.\/]\d{1,2}[.\/]\d{4}\z/
          d = Date.strptime(s.tr('/', '.'), '%d.%m.%Y')
        end
      rescue ArgumentError
        d = nil
      end
      if d
        [d.iso8601, nil]
      else
        [nil, format(tx("'%s' is not a valid date (YYYY-MM-DD)", "'%s' nie jest poprawną datą (RRRR-MM-DD)"), s)]
      end
    when 'bool'
      v = s.downcase
      if BOOL_TRUE.include?(v)
        ['1', nil]
      elsif BOOL_FALSE.include?(v)
        ['0', nil]
      else
        [nil, format(tx("'%s' is not Yes/No", "'%s' nie jest wartością Tak/Nie"), s)]
      end
    when 'list'
      opt = fd.list_options.find { |o| o.to_s.downcase == s.downcase }
      if opt
        [opt.to_s, nil]
      else
        [nil, format(tx("'%s' is not on the list (%s)", "'%s' nie ma na liście (%s)"), s, fd.list_options.join(' | '))]
      end
    when 'user'
      u = User.find_by(login: s) || User.where('LOWER(login) = ?', s.downcase).first
      u ? [u.id.to_s, nil] : [nil, format(tx("User '%s' not found", "Nie znaleziono użytkownika '%s'"), s)]
    when 'issue_ref'
      m = s.match(/\A#?(\d+)\z/)
      if m && Issue.exists?(id: m[1].to_i)
        [m[1], nil]
      else
        [nil, format(tx("Issue '%s' not found", "Nie znaleziono zgłoszenia '%s'"), s)]
      end
    else
      [s, nil]
    end
  end

  def validate_rows(raw_rows, present_keys)
    present = present_keys.to_a
    cols    = columns.index_by(&:key)
    ids_in_file = raw_rows.map { |_, h| h['id'].to_s.strip }.select { |s| s =~ /\A\d+\z/ }.map(&:to_i)
    existing = HrzcmCi.where(j_ci_class_id: @ci_class.id, id: ids_in_file).index_by(&:id)
    ex_cf    = HrzcmCiCustomFieldValue.where(j_ci_id: existing.keys).group_by(&:j_ci_id)
    name_index = Hash.new { |h, k| h[k] = [] }
    HrzcmCi.where(j_ci_class_id: @ci_class.id).pluck(:id, :b_name_abbr, :b_name_full).each do |cid, a, f|
      k = name_key(a, f)
      name_index[k] << cid if k
    end
    cf_defs    = @ci_class.inherited_custom_field_defs
    seen_names = {}
    seen_ids   = {}
    fk_specs   = {
      'location' => [loc_index, 'j_location_id', tx('location', 'lokalizacja')],
      'status'   => [status_index, 'j_status_id', 'status']
    }

    raw_rows.map do |line, h|
      errs  = []
      attrs = {}
      cf    = {}
      ci    = nil

      id_s = h['id'].to_s.strip
      if id_s.present?
        if id_s =~ /\A\d+\z/
          ci = existing[id_s.to_i]
          if ci.nil?
            errs << format(tx("ID %s does not exist in class '%s'", "ID %s nie istnieje w klasie '%s'"), id_s, @ci_class.to_s)
          elsif seen_ids[ci.id]
            errs << format(tx('Duplicate ID %s (also in row %s)', 'Zdublowane ID %s (także w wierszu %s)'), id_s, seen_ids[ci.id])
          else
            seen_ids[ci.id] = line
          end
        else
          errs << format(tx("Invalid ID '%s'", "Niepoprawne ID '%s'"), id_s)
        end
      end

      (%w[b_name_full b_name_abbr b_producer b_model b_tag_serial b_url_doc b_comment] & cols.keys).each do |k|
        next unless present.include?(k)
        v = h[k].to_s.strip
        attrs[k] = v unless v.empty?
      end

      fk_specs.each do |key, spec|
        next unless present.include?(key) && cols[key]
        v = h[key].to_s.strip
        next if v.empty?
        rec, err = resolve(spec[0], v, spec[2])
        if err
          errs << err
        else
          attrs[spec[1]] = rec.id
        end
      end

      cols.each_value do |col|
        next unless col.kind == :cf && present.include?(col.key)
        s = h[col.key].to_s.strip
        next if s.empty?
        val, err = parse_cf(col.fd, s)
        if err
          errs << "#{col.label}: #{err}"
        else
          cf[col.fd.id] = val
        end
      end

      cur_cf = ci ? ex_cf.fetch(ci.id, []).index_by(&:j_field_def_id) : {}
      cf_defs.each do |fd|
        next unless fd.is_required && ci.nil?
        eff = if cf.key?(fd.id)
                cf[fd.id]
              elsif ci
                cur_cf[fd.id]&.value
              else
                fd.default_value
              end
        if eff.to_s.strip.empty?
          errs << format(tx("Required field '%s' is empty", "Pole wymagane '%s' jest puste"), fd.b_name)
        end
      end

      eff_full = attrs.key?('b_name_full') ? attrs['b_name_full'] : ci&.b_name_full
      eff_abbr = attrs.key?('b_name_abbr') ? attrs['b_name_abbr'] : ci&.b_name_abbr
      key = name_key(eff_abbr, eff_full)
      if key.nil?
        errs << tx('At least one name (full or abbreviated) is required', 'Wymagana jest co najmniej jedna nazwa (pełna lub skrócona)')
      else
        old_key = ci ? name_key(ci.b_name_abbr, ci.b_name_full) : nil
        if ci.nil? || key != old_key
          others = name_index.fetch(key, []) - [ci&.id]
          if others.any?
            errs << format(tx("Name '%s' already exists in this class (ID %s)", "Nazwa '%s' już istnieje w tej klasie (ID %s)"),
                           eff_abbr.to_s.strip.presence || eff_full.to_s.strip, others.first)
          end
        end
        if seen_names[key]
          errs << format(tx("Name '%s' is duplicated in the file (row %s)", "Nazwa '%s' jest zdublowana w pliku (wiersz %s)"),
                         eff_abbr.to_s.strip.presence || eff_full.to_s.strip, seen_names[key])
        else
          seen_names[key] = line
        end
      end

      obj = HrzcmCi.new(j_ci_class_id: @ci_class.id)
      obj.assign_attributes((ci ? ci.attributes.slice(*HrzcmCiTransfer::BASE_ATTRS) : {}).merge(attrs))
      errs.concat(obj.errors.full_messages) unless obj.valid?

      changes = []
      if ci
        attr_label = lambda do |k|
          c = if k == 'j_location_id' then cols['location']
              elsif k == 'j_status_id' then cols['status']
              else cols[k]
              end
          c ? c.label : k
        end
        attrs.each { |k, v| changes << attr_label.call(k) if ci[k].to_s != v.to_s }
        cf.each do |fid, v|
          next if cur_cf[fid]&.value.to_s == v.to_s
          fd = cf_defs.find { |d| d.id == fid }
          changes << (fd ? fd.b_name : "CF #{fid}")
        end
      end

      label = (eff_abbr.to_s.strip.presence || eff_full.to_s.strip.presence || (ci ? "ID #{ci.id}" : "##{line}")).to_s
      action = if ci.nil?
                 id_s.present? ? 'invalid' : 'create'
               elsif changes.any?
                 'update'
               else
                 'unchanged'
               end
      HrzcmCiTransfer::Entry.new(line: line, action: action, ci_id: ci&.id, label: label,
                                 attrs: attrs, cf: cf, errors: errs, changes: changes)
    end
  end

  def apply!(entries, filename = nil)
    stats = { created: 0, updated: 0, unchanged: 0, skipped: 0 }
    HrzcmCi.transaction do
      entries.each do |e|
        if e.errors.any?
          stats[:skipped] += 1
          next
        end
        if e.action == 'unchanged'
          stats[:unchanged] += 1
          next
        end
        ci = e.action == 'create' ? HrzcmCi.new(j_ci_class_id: @ci_class.id) : HrzcmCi.find(e.ci_id)
        ci.assign_attributes(e.attrs)
        ci.save!
        cf = e.cf.dup
        if e.action == 'create'
          @ci_class.inherited_custom_field_defs.each do |fd|
            cf[fd.id] = fd.default_value if !cf.key?(fd.id) && fd.default_value.present?
          end
        end
        cf.each do |fid, val|
          cfv = HrzcmCiCustomFieldValue.find_or_initialize_by(j_ci_id: ci.id, j_field_def_id: fid)
          next if cfv.persisted? && cfv.value.to_s == val.to_s
          cfv.value = val.to_s
          cfv.save!
        end
        HrzcmCiAudit.log(ci, action: 'update', field: 'Import XLSX', old_val: nil, new_val: filename.to_s)
        if e.action == 'create'
          stats[:created] += 1
        else
          stats[:updated] += 1
        end
      end
    end
    stats
  end
end
