# frozen_string_literal: true

module Core
  # Read-only admin list of imported SSH sessions.
  class Admin::SshSessionsController < Admin::ApplicationController
    before_action :octo_authorize!

    def index
      @search = Core::SshSession.ransack(params[:q])
      @cluster_filter_missing = params.dig(:q, :cluster_id_eq).blank?
      @project_id = params[:project_id].presence&.to_i
      @sessions = sessions_scope.page(params[:page])
    end

    def reasons; end

    private

    def sessions_scope
      return Core::SshSession.none if @cluster_filter_missing

      scope = @search.result(distinct: true).includes(:cluster)
      scope = filter_by_project(scope, @project_id) if @project_id
      scope.order(started_at: :desc)
    end

    def filter_by_project(scope, project_id)
      scope.where(
        'core_ssh_sessions.username IN (' \
        'SELECT login FROM core_members WHERE project_id = :id ' \
        'UNION SELECT login FROM core_removed_members WHERE project_id = :id)',
        id: project_id
      )
    end
  end
end
