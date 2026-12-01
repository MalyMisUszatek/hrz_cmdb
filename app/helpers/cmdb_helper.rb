#-------------------------------------------------------------------------------------------#
# Redmine CMDB plugin - CmdbHelper                                                          #
# Copyright (C) 2025 Franz Apeltauer - GNU AGPLv3                                           #
#-------------------------------------------------------------------------------------------#
module CmdbHelper
  def can_view_cmdb?
    HrzCmdb::PermissionHelper.user_has_permission?(User.current, 'view_cmdb') ||
    HrzCmdb::PermissionHelper.user_has_permission?(User.current, 'edit_cmdb') ||
    HrzCmdb::PermissionHelper.user_has_permission?(User.current, 'edit_basic_data')
  end

  def can_edit_cmdb?
    HrzCmdb::PermissionHelper.user_has_permission?(User.current, 'edit_cmdb')
  end

  def can_edit_basic_data?
    HrzCmdb::PermissionHelper.user_has_permission?(User.current, 'edit_basic_data')
  end

  def format_documentation_link(documentation)
    return '' if documentation.blank?
    if documentation.starts_with?('tiki:')
      page_name = documentation.sub('tiki:', '')
      link_to documentation, "#", onclick: "HrzCmdb.openTiki('#{page_name}'); return false;",
              class: 'documentation-link', target: '_blank'
    elsif documentation =~ /\Ahttps?:\/\//
      link_to documentation, documentation, class: 'documentation-link', target: '_blank'
    else
      content_tag :span, documentation, class: 'documentation-text'
    end
  end

  def location_breadcrumb(location)
    parts = []
    current = location
    while current
      parts.unshift(link_to(current.b_name_abbr || current.b_name_full,
                           "#", onclick: "HrzCmdb.loadLocation(#{current.id}); return false;"))
      current = current.parent1
    end
    safe_join(parts, ' > ')
  end

  def render_location_tree_options(selected_id = nil, exclude_id = nil)
    options = []
    HrzcmLocatHier.ordered_by_level.each do |hierarchy|
      options << content_tag(:optgroup, label: hierarchy.b_name_abbr) do
        locations = HrzcmLocation.for_type(hierarchy.id).ordered_by_b_name_abbr
        locations = locations.where.not(id: exclude_id) if exclude_id
        options_from_collection_for_select(locations, :id, :display_name, selected_id)
      end
    end
    safe_join(options)
  end

  def cmdb_icon(type)
    case type
    when 'folder', 'location_with_children' then content_tag(:span, '📁', class: 'icon icon-folder')
    when 'page',   'location'               then content_tag(:span, '📄', class: 'icon icon-page')
    when 'add',    'new'                    then content_tag(:span, '➕', class: 'icon icon-add')
    else                                         content_tag(:span, '▪',  class: 'icon icon-default')
    end
  end

  def cmdb_javascript_translations
    translations = {
      select_item:    l('hrz_cmdb.select_item'),
      save:           l('hrz_cmdb.buttons.save'),
      cancel:         l('hrz_cmdb.buttons.cancel'),
      create:         l('hrz_cmdb.buttons.create'),
      confirm_delete: l(:text_are_you_sure)
    }
    javascript_tag "window.hrz_cmdb_translations = #{translations.to_json};"
  end

  def format_query_result_value(record, column)
    if column.to_s.start_with?('cf_')
      bkey = column.to_s.sub('cf_', '')
      fd   = HrzcmCiCustomFieldDef.find_by(b_key: bkey)
      return '&mdash;'.html_safe unless fd
      cfv  = HrzcmCiCustomFieldValue.find_by(j_ci_id: record.id, j_field_def_id: fd.id)
      return cfv ? cfv.display_value.to_s : ''
    end
    case column
    when 'relations_out'
      rels = HrzcmCiRelation.where(source_ci_id: record.id)
                            .includes(:target_ci).order(:relation_type)
      return '&mdash;'.html_safe if rels.empty?
      safe_join(rels.map { |r|
        tgt = r.target_ci&.b_name_abbr || r.target_ci&.b_name_full || "CI##{r.target_ci_id}"
        content_tag(:span, class: 'cmdb-rel-badge') {
          content_tag(:span, I18n.t("hrz_cmdb.ci_relations.types.#{r.relation_type}", default: r.relation_type), class: 'cmdb-rel-type') +
          ' &rarr; '.html_safe +
          content_tag(:span, tgt, class: 'cmdb-rel-target')
        }
      }, ' '.html_safe)
    when 'relations_in'
      rels = HrzcmCiRelation.where(target_ci_id: record.id)
                            .includes(:source_ci).order(:relation_type)
      return '&mdash;'.html_safe if rels.empty?
      safe_join(rels.map { |r|
        src = r.source_ci&.b_name_abbr || r.source_ci&.b_name_full || "CI##{r.source_ci_id}"
        content_tag(:span, class: 'cmdb-rel-badge') {
          content_tag(:span, src, class: 'cmdb-rel-target') +
          ' &rarr; '.html_safe +
          content_tag(:span, I18n.t("hrz_cmdb.ci_relations.types.#{r.relation_type}", default: r.relation_type), class: 'cmdb-rel-type')
        }
      }, ' '.html_safe)
    when 'j_ci_class_id'    then HrzcmCiClass.find_by(id: record.try(:j_ci_class_id))&.b_name_full.to_s
    when 'j_location_id'    then HrzcmLocation.find_by(id: record.try(:j_location_id))&.b_name_full.to_s
    when 'j_status_id'      then HrzcmLifecycleStatus.find_by(id: record.try(:j_status_id))&.b_name_full.to_s
    when 'j_type_id'        then HrzcmLocatHier.find_by(id: record.try(:j_type_id))&.b_name_abbr.to_s
    when 'j_part_of1_id'    then HrzcmLocation.find_by(id: record.try(:j_part_of1_id))&.b_name_full.to_s
    when 'j_subclass_of_id' then HrzcmCiClass.find_by(id: record.try(:j_subclass_of_id))&.b_name_full.to_s
    when 'created_on', 'updated_on'
      record.try(column)&.strftime('%Y-%m-%d %H:%M').to_s
    else
      record.try(column).to_s
    end
  end

  # EN/PL label for a custom field definition (EN default for non-PL locales)
  def cf_def_label(fd)
    en = fd.respond_to?(:b_name_en) ? fd.b_name_en.to_s : ''
    return fd.b_name.to_s if I18n.locale.to_s == 'pl'
    en.present? ? en : fd.b_name.to_s
  end

  # Human-readable value of a query filter (FK ids -> names)
  def query_filter_value_label(f)
    field = f['field'].to_s
    value = f['value'].to_s
    return value if value.blank?
    name =
      case field
      when 'j_ci_class_id', 'j_subclass_of_id' then HrzcmCiClass.find_by(id: value)&.b_name_full
      when 'j_location_id', 'j_part_of1_id'    then HrzcmLocation.find_by(id: value)&.b_name_full
      when 'j_status_id'                       then HrzcmLifecycleStatus.find_by(id: value)&.b_name_full
      when 'j_type_id'                         then HrzcmLocatHier.find_by(id: value)&.b_name_abbr
      end
    name.presence || value
  end

  # Column label used in results table, preview and CSV
  def query_column_label(col)
    col = col.to_s
    if col.start_with?('cf_')
      fd = HrzcmCiCustomFieldDef.find_by(b_key: col.sub('cf_', ''))
      return fd ? cf_def_label(fd) : col
    end
    l("hrz_cmdb.fields.#{col}", default: col)
  end

  # Checks if an entity type is visible for current user in given context
  # @param entity_type [String] e.g. 'ci'
  # @param context     [String] 'list' or 'detail'
  def entity_visible?(entity_type, context: 'both')
    HrzcmVisibilityRule.visible?(User.current, entity_type, context: context)
  end

  # Checks if a specific field is visible for current user
  # @param entity_type [String]
  # @param field_name  [String]
  # @param context     [String] 'list' or 'detail'
  def field_visible?(entity_type, field_name, context: 'both')
    HrzcmVisibilityRule.visible?(User.current, entity_type,
                                  field_name: field_name, context: context)
  end

  # Returns hash of field => visible? for an entity type
  def visible_fields_map(entity_type, context: 'both')
    HrzcmVisibilityRule.fields_map(User.current, entity_type, context: context)
  end


  # Returns current visibility for admin panel checkbox
  def current_rule(global_rules, rules_by_group, group, entity_type, field_name, apply_to)
    fn = field_name.nil? ? '_entity_' : field_name
    key = "#{group&.id}|#{entity_type}|#{fn}|#{apply_to}"
    src = group ? rules_by_group[group] : global_rules
    rule = src&.dig(key)
    rule ? rule.visible : true  # domyślnie widoczne
  end

end
