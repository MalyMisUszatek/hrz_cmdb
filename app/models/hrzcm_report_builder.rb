# CSV/HTML report builder for CMDB queries: related CIs (depth 0..3) and Redmine issues.
# Layout B: one row per relation step; CI without relations gets one row.
# build returns [headers, rows, root_cols, meta]; meta[i] = {ci_id:, rel_id:}
class HrzcmReportBuilder
  MAX_DEPTH = 3
  MAX_ROWS  = 50_000
  ISSUE_SOURCES = %w[none link cf both].freeze
  ISSUE_FORMATS = %w[split single].freeze
  REL_COLS = %w[b_name_full b_name_abbr j_ci_class_id j_status_id j_location_id].freeze

  class TooManyRows < StandardError; end

  def self.normalize(opts)
    o = (opts || {}).to_h.stringify_keys
    {
      'depth'          => [[o['depth'].to_i, 0].max, MAX_DEPTH].min,
      'direction'      => %w[out in both].include?(o['direction'].to_s) ? o['direction'].to_s : 'both',
      'relation_types' => Array(o['relation_types']).map(&:to_s) & HrzcmCiRelation::RELATION_TYPES,
      'issues'         => ISSUE_SOURCES.include?(o['issues'].to_s) ? o['issues'].to_s : 'none',
      'issue_format'   => ISSUE_FORMATS.include?(o['issue_format'].to_s) ? o['issue_format'].to_s : 'split'
    }
  end

  def self.report_mode?(query)
    return false unless query && query.entity_type == 'ci'
    o = normalize(query.report_options_data)
    o['depth'] > 0 || o['issues'] != 'none'
  end

  def self.for_view(query, entries, cell:, label:)
    new(query, entries, query.report_options_data, cell: cell, label: label).build
  rescue TooManyRows
    nil
  end

  def initialize(query, scope, options, cell:, label:)
    @query, @scope = query, scope
    @o = self.class.normalize(options)
    @cell, @label = cell, label
    @pl = I18n.locale.to_s == 'pl'
    @walk_count = 0
    @ci_cache = {}
  end

  def build
    cis = @scope.to_a
    root_cols = @query.columns_data - HrzcmQuery::VIRTUAL_FIELDS
    root_cols = @query.default_columns if root_cols.empty?
    depth = @o['depth']

    headers = root_cols.map { |c| @label.call(c) }
    if depth > 0
      headers += [tx('Level', 'Poziom'), tx('Relation type', 'Typ relacji'),
                  tx('Direction', 'Kierunek'), tx('Path', 'Ścieżka')]
      headers += REL_COLS.map { |c| tx('Related: ', 'Powiązane: ') + @label.call(c).to_s }
    end
    headers += issue_headers

    imap = issue_map(cis)
    rows = []
    meta = []
    cis.each do |ci|
      base = root_cols.map { |c| @cell.call(ci, c) }
      iss  = issue_cells(imap[ci.id] || [])
      if depth == 0
        rows << (base + iss)
        meta << { ci_id: ci.id, rel_id: nil }
      else
        rel = related_rows(ci)
        if rel.empty?
          rows << (base + [''] * (4 + REL_COLS.size) + iss)
          meta << { ci_id: ci.id, rel_id: nil }
        else
          rel.each do |lvl, type, dir, path, rci|
            rows << (base + [lvl, type, dir, path] + REL_COLS.map { |c| @cell.call(rci, c) } + iss)
            meta << { ci_id: ci.id, rel_id: rci.id }
          end
        end
      end
      raise TooManyRows if rows.size > MAX_ROWS
    end
    [headers, rows, root_cols, meta]
  end

  private

  def tx(en, pl)
    @pl ? pl : en
  end

  def rel_label(type, dir = 'out')
    key = dir == 'in' ? (HrzcmCiRelation.new(relation_type: type).inverse_type || type) : type
    I18n.t("hrz_cmdb.ci_relations.types.#{key}", default: key)
  end

  def ci_name(ci)
    ci.b_name_abbr.presence || ci.b_name_full.to_s
  end

  def ci_obj(id)
    @ci_cache[id] ||= HrzcmCi.find_by(id: id)
  end

  def adjacency
    @adjacency ||= begin
      h = Hash.new { |hh, k| hh[k] = [] }
      rels = HrzcmCiRelation.all
      rels = rels.where(relation_type: @o['relation_types']) if @o['relation_types'].any?
      want_out = %w[out both].include?(@o['direction'])
      want_in  = %w[in both].include?(@o['direction'])
      rels.each do |r|
        h[r.source_ci_id] << [r.relation_type, 'out', r.target_ci_id] if want_out
        h[r.target_ci_id] << [r.relation_type, 'in',  r.source_ci_id] if want_in
      end
      h
    end
  end

  def related_rows(ci)
    acc = []
    walk(ci.id, 0, [ci.id], ci_name(ci), acc)
    acc
  end

  def walk(ci_id, level, visited, path_str, acc)
    return if level >= @o['depth']
    adjacency[ci_id].each do |type, dir, other_id|
      next if visited.include?(other_id)
      other = ci_obj(other_id)
      next unless other
      lt    = rel_label(type, dir)
      arrow = "-[#{lt}]->"
      path  = "#{path_str} #{arrow} #{ci_name(other)}"
      acc << [level + 1, lt, (dir == 'out' ? tx('outgoing', 'wychodząca') : tx('incoming', 'przychodząca')), path, other]
      @walk_count += 1
      raise TooManyRows if @walk_count > MAX_ROWS
      walk(other_id, level + 1, visited + [other_id], path, acc)
    end
  end

  def issue_headers
    return [] if @o['issues'] == 'none'
    if @o['issue_format'] == 'single'
      [tx('Issues', 'Zgłoszenia')]
    else
      [tx('Issue #', 'Nr zgłoszenia'), tx('Issue subject', 'Temat zgłoszenia'), tx('Issue assignee', 'Osoba przypisana')]
    end
  end

  def issue_map(cis)
    return {} if @o['issues'] == 'none' || cis.empty?
    ids = cis.map(&:id)
    pairs = []
    if %w[link both].include?(@o['issues'])
      pairs += HrzcmCiIssue.where(ci_id: ids).pluck(:ci_id, :issue_id)
    end
    if %w[cf both].include?(@o['issues'])
      def_ids = HrzcmCiCustomFieldDef.where(field_type: 'issue_ref').pluck(:id)
      if def_ids.any?
        HrzcmCiCustomFieldValue.where(j_ci_id: ids, j_field_def_id: def_ids).pluck(:j_ci_id, :value).each do |cid, v|
          pairs << [cid, v.to_i] if v.to_i > 0
        end
      end
    end
    issues = Issue.where(id: pairs.map(&:last).uniq).includes(:assigned_to).index_by(&:id)
    map = {}
    pairs.uniq.each do |cid, iid|
      (map[cid] ||= []) << issues[iid] if issues[iid]
    end
    map
  end

  def assignee_name(issue)
    u = issue.assigned_to
    return tx('Unassigned', 'Nieprzypisane') unless u
    u.is_a?(User) ? "#{u.firstname} #{u.lastname}" : u.to_s
  end

  def issue_cells(list)
    return [] if @o['issues'] == 'none'
    if @o['issue_format'] == 'single'
      [list.map { |i| "##{i.id}: #{i.subject} (#{assignee_name(i)})" }.join('; ')]
    else
      [list.map { |i| "##{i.id}" }.join('; '),
       list.map { |i| i.subject.to_s }.join('; '),
       list.map { |i| assignee_name(i) }.join('; ')]
    end
  end
end
