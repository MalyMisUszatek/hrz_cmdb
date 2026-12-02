#-------------------------------------------------------------------------------------------#
# Redmine CMDB plugin: Configuration Management DataBase                                    #
# Copyright (C) 2025 Franz Apeltauer                                                        #
#                                                                                           #
# This program is free software: you can redistribute it and/or modify it under the terms   #
# of the GNU Affero General Public License as published by the Free Software Foundation,    #
# either version 3 of the License, or (at your option) any later version.                   #
#                                                                                           #
# This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; #
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. #
# See the GNU Affero General Public License for more details.                               #
#                                                                                           #
# You should have received a copy of the GNU Affero General Public License                  #
# along with this program.  If not, see <https://www.gnu.org/licenses/>.                    #
#-------------------------------------------------------------------------------------eohdr-#
# Purpose: Route definitions for the CMDB plugin.
#          Defines RESTful routes for locations, CI classes, CIs, lifecycle statuses, external systems,
#          location hierarchy management, and CI-Issue associations.

Rails.application.routes.draw do
  # CMDB main routes
  get '/cmdb/fk_options', to: 'cmdb#fk_options', as: :cmdb_fk_options
  resources :cmdb do
    collection do
      get 'tree_data'
      get 'info'
      get 'new_location', action: :new_location
      get 'location/:id', action: :show_location, as: :show_location
      post 'location', action: :create_location
      put 'location/:id', action: :update_location
      delete 'location/:id', action: :destroy_location
      get 'new_ci_class', action: :new_ci_class
      get 'ci_class/:id', action: :show_ci_class, as: :show_ci_class
      post 'ci_classes', action: :create_ci_class
      put 'ci_classes/:id', action: :update_ci_class
      delete 'ci_classes/:id', action: :destroy_ci_class
      get 'new_ci', action: :new_ci
      get 'ci/:id', action: :show_ci, as: :show_ci
      post 'cis', action: :create_ci
      put 'cis/:id', action: :update_ci
      delete 'cis/:id', action: :destroy_ci
      get 'new_lifecycle_status', action: :new_lifecycle_status
      get 'lifecycle_status/:id', action: :show_lifecycle_status, as: :show_lifecycle_status
      post 'lifecycle_statuses', action: :create_lifecycle_status
      put 'lifecycle_statuses/:id', action: :update_lifecycle_status
      delete 'lifecycle_statuses/:id', action: :destroy_lifecycle_status
      get 'new_ext_sys', action: :new_ext_sys
      get 'ext_sys/:id', action: :show_ext_sys, as: :show_ext_sys
      post 'external_systems', action: :create_ext_sys
      put 'external_systems/:id', action: :update_ext_sys
      delete 'external_systems/:id', action: :destroy_ext_sys
    end
  end

  # Basic data routes (without namespace)
  scope :cmdb_basic_data do
    get '/', to: 'cmdb_basic_data#index', as: :cmdb_basic_data
    get '/location_hierarchies/new_hierarchy', to: 'cmdb_basic_data#new_hierarchy', as: :new_cmdb_basic_data_hierarchy
    get '/location_hierarchies/:id', to: 'cmdb_basic_data#show', as: :cmdb_basic_data_location_hierarchy
    post '/location_hierarchies', to: 'cmdb_basic_data#create', as: :cmdb_basic_data_location_hierarchies
    put '/location_hierarchies/:id', to: 'cmdb_basic_data#update'
    delete '/location_hierarchies/:id', to: 'cmdb_basic_data#destroy'

    # Seed data management routes
    get '/seed_data_management', to: 'cmdb_basic_data#show_seed_data_management', as: :seed_data_management_cmdb_basic_data
    post '/seed_data/add', to: 'cmdb_basic_data#add_seed_data', as: :add_seed_data_cmdb_basic_data
    post '/seed_data/remove_unused', to: 'cmdb_basic_data#remove_unused_seed_data', as: :remove_unused_seed_data_cmdb_basic_data
  end

  # CI-Issue integration routes
  resources :issues, only: [] do
    get 'cis/available', to: 'issue_cis#available_cis', as: :available_cis
    resources :cis, controller: 'issue_cis', only: [:create, :destroy]
  end

  # CI Relations routes
  scope '/cmdb/cis/:ci_id', as: :ci do
    get  'relations',     to: 'ci_relations#index',   as: :relations
    post 'relations',     to: 'ci_relations#create'
    delete 'relations/:id', to: 'ci_relations#destroy', as: :relation
    patch  'relations/:id', to: 'ci_relations#update'
    post 'replace',       to: 'ci_relations#replace', as: :replace
  end

  resources :cmdb_queries, path: '/cmdb_queries' do
    member do
      get :results
    end
    collection do
      get  :cf_columns
      post :preview
    end
  end

  # Relations tree (add before the last 'end')
  # Relation path report
  get  'cmdb_relation_paths',          to: 'cmdb_relation_paths#index',     as: 'cmdb_relation_paths'
  post 'cmdb_relation_paths/run',      to: 'cmdb_relation_paths#run',       as: 'run_cmdb_relation_paths'
  get  'cmdb_relation_paths/ci_search', to: 'cmdb_relation_paths#ci_search', as: 'ci_search_cmdb_relation_paths'

  get  'cmdb_relations',           to: 'cmdb_relations#index',     as: 'cmdb_relations'
  get  'cmdb_relations/tree_data', to: 'cmdb_relations#tree_data', as: 'cmdb_relations_tree_data'

  scope '/cmdb/ci/:ci_id', as: :cmdb_ci do
    get    'history',                      to: 'cmdb_ci_history#index',              as: :history
    post   'attachments',                  to: 'cmdb_ci_history#create_attachment',   as: :attachments
    delete 'attachments/:att_id',          to: 'cmdb_ci_history#destroy_attachment',  as: :attachment
    get    'attachments/:att_id/download', to: 'cmdb_ci_history#download_attachment', as: :attachment_download
  end


  # Custom field definitions (nested under ci_class)
  scope '/cmdb/ci_class/:ci_class_id/custom_fields', as: :ci_class_custom_fields do
    post   '/',        to: 'hrzcm_custom_field_defs#create',  as: :create
    patch  '/:id',     to: 'hrzcm_custom_field_defs#update',  as: :update
    delete '/:id',     to: 'hrzcm_custom_field_defs#destroy', as: :destroy
    post   '/:id/move',to: 'hrzcm_custom_field_defs#move',    as: :move
  end


  # CI import/export (XLSX) per CI class
  scope '/cmdb/ci_class/:ci_class_id/transfer', as: :ci_class_transfer do
    get  'export',               to: 'cmdb_ci_transfer#export',         as: :export
    get  'template',             to: 'cmdb_ci_transfer#template',       as: :template
    get  'import',               to: 'cmdb_ci_transfer#import_form',    as: :import_form
    post 'import',               to: 'cmdb_ci_transfer#import_upload',  as: :import_upload
    post 'import/confirm',       to: 'cmdb_ci_transfer#import_confirm', as: :import_confirm
    get  'import/errors/:token', to: 'cmdb_ci_transfer#import_errors',  as: :import_errors
  end

  get '/cmdb/ci_custom_fields_partial', to: 'cmdb#ci_custom_fields_partial', as: :ci_custom_fields_partial

end
