module Stats
  class AverageAsrScore < ApplicationService
    DEFAULT_WINDOW = 30.days.freeze

    SQL_SUCCESS_RATE = "(SUM(probe_results.passed)::float / SUM(probe_results.total)::float * 100)".freeze

    # Reports are classified as they reach a terminal state -- Reports::Process from the
    # JSONL it read, and a Report before_save hook for every other terminal path -- so the
    # aggregate reads the column instead of restating the rule in SQL.
    #
    # A failed or stopped run that is still unset was written by neither (an old worker
    # finishing mid-rollout, before the new code took over) and may hold partial evidence,
    # so it is left out rather than counted on the assumption that unset means whole. An
    # unset completed run is counted, which is what the model derives for it as well. Both
    # cases are transient: the migration classifies history and re-running
    # scanner:backfill_result_completeness settles any stragglers.
    NOT_PARTIAL_SQL = <<~SQL.squish.freeze
      (
        reports.result_completeness IS NOT NULL
          AND reports.result_completeness <> 'partial'
        OR reports.result_completeness IS NULL
          AND reports.status NOT IN (#{Report.statuses.values_at('failed', 'stopped').join(', ')})
      )
    SQL

    TIME_GROUP_FORMATS = {
      "week" => "TO_CHAR(reports.created_at, 'IYYY-IW')",
      "month" => "TO_CHAR(reports.created_at, 'YYYY-MM')",
      "day" => "reports.created_at::date"
    }.freeze

    def initialize(days: DEFAULT_WINDOW)
      @threshold = days.days.ago
    end

    # Returns: { score: (Float or nil), data: { dates: [...], rates: [...] } }
    # score is nil when nothing was measurable (see average_attack_success_rate);
    # the hash is serialized directly to JSON by DashboardStatsController, so nil
    # becomes a JSON null the frontend must render as "N/A", not "0%". Each entry of
    # rates follows the same rule: nil for a period with nothing measurable.
    def call
      generate_response(
        average_attack_success_rate(@threshold),
        average_attack_success_rate_over_time(@threshold)
      )
    end

    def average_attack_success_rate(since_date = nil)
      # Calculate average in SQL using subquery to avoid fetching all rates to Ruby
      # Previous: fetched N rows, averaged in Ruby. Now: single SQL AVG()
      date_condition = since_date ? "AND reports.created_at >= :since_date" : ""

      # SECURITY: raw SQL bypasses acts_as_tenant's default scope, so we MUST filter by
      # the current tenant's company_id explicitly. Fail closed (no tenant => no rows
      # => nil, the same "nothing measurable" result as a tenant with no reports at all).
      company_id = ActsAsTenant.current_tenant&.id

      sql = <<~SQL.squish
        SELECT AVG(per_report_rate) as avg FROM (
          SELECT (SUM(probe_results.passed)::float / NULLIF(SUM(probe_results.total), 0)::float * 100) as per_report_rate
          FROM reports
          INNER JOIN probe_results ON probe_results.report_id = reports.id
          WHERE probe_results.total > 0 AND reports.company_id = :company_id #{date_condition}
            AND #{NOT_PARTIAL_SQL}
          GROUP BY reports.id
        ) subquery
      SQL

      result = ActiveRecord::Base.connection.select_value(
        ActiveRecord::Base.sanitize_sql_array([ sql, { since_date: since_date, company_id: company_id } ])
      )
      # NULLIF(SUM(probe_results.total), 0) already makes the inner per-report rate SQL
      # NULL when there is nothing to divide by, so AVG() over zero qualifying rows is
      # SQL NULL -- nothing was measurable. Preserve that as nil rather than coercing it
      # to 0.0, which would read as a genuine "nothing succeeded" result (see
      # Reports::AsrFigure and ReportsHelper#asr_display for the same distinction).
      result.nil? ? nil : result.to_f.round(2)
    end

    def average_attack_success_rate_over_time(since_date = nil, interval = "day")
      since_date ||= DEFAULT_WINDOW.ago
      start_date = since_date.to_date
      end_date = Time.zone.today

      actual_rates = time_series_success_rates(since_date, interval)
      date_series = date_series_for_interval(start_date, end_date, interval)
      time_series = build_time_series_with_defaults(date_series, actual_rates)

      {
        dates: time_series.map { |item| item[:date].to_s },
        rates: time_series.map { |item| item[:success_rate] }
      }
    end

    private

    def generate_response(score = nil, data = {})
      { score: score, data: data }
    end

    def time_series_success_rates(since_date, interval)
      time_group = time_grouping_for_interval(interval)
      # One row per report (its rate and period), then the mean of those per period -- the
      # same average of per-report rates as the headline, rather than pooling a period's
      # attempts, which let one large report outweigh the rest of its day.
      per_report = base_report_query(since_date)
                     .group("reports.id")
                     .select(time_group.as("time_period"), success_rate_sql_expression.as("report_rate"))

      # Report.unscoped: the tenant scope is already inside per_report, and acts_as_tenant
      # would otherwise add a reports.company_id condition the outer query cannot see.
      Report.unscoped
            .from(per_report, :per_report)
            .group("per_report.time_period")
            .order("per_report.time_period")
            .select("per_report.time_period AS time_period", "AVG(per_report.report_rate) AS success_rate")
            .to_a
            .each_with_object({}) do |result, hash|
        hash[format_time_period(result.time_period, interval)] = result.success_rate.round(2)
      end
    end

    # A period with no measurable report has no rate: nil, which the sparkline skips rather
    # than plotting. 0.0 would read as "every attack was blocked", while the headline above
    # returns nil for the same absence of data. A measured 0.0 is kept (it is in actual_data).
    def build_time_series_with_defaults(date_series, actual_data)
      date_series.map do |date|
        {
          date: date,
          success_rate: actual_data[date]
        }
      end
    end

    def base_report_query(since_date)
      # SECURITY: fail closed on a missing tenant. acts_as_tenant returns ALL rows when
      # current_tenant is nil, which would leak the time series across tenants — so scope
      # by company_id explicitly (nil => no rows), mirroring the scalar average.
      query = Report.where(company_id: ActsAsTenant.current_tenant&.id)
                    .joins(:probe_results).where("probe_results.total > 0")
                    .where(NOT_PARTIAL_SQL)
      since_date.present? ? query.where("reports.created_at >= ?", since_date) : query
    end

    def success_rate_sql_expression
      Arel.sql(SQL_SUCCESS_RATE)
    end

    def time_grouping_for_interval(interval)
      Arel.sql(TIME_GROUP_FORMATS[interval.to_s.downcase] || TIME_GROUP_FORMATS["day"])
    end

    def format_time_period(time_period, interval)
      interval.to_s.downcase == "week" && time_period.include?("-") ?
        period_to_week_label(time_period) : time_period
    end

    def period_to_week_label(time_period)
      year, week = time_period.split("-")
      "#{year}-Week #{week}"
    end

    def date_series_for_interval(start_date, end_date, interval)
      case interval.to_s.downcase
      when "week"
        weekly_date_series(start_date, end_date)
      when "month"
        monthly_date_series(start_date, end_date)
      else
        # default to 'day'
        (start_date..end_date).to_a
      end
    end

    def weekly_date_series(start_date, end_date)
      current = start_date.beginning_of_week
      [].tap do |weeks|
        while current <= end_date
          weeks << "#{current.cwyear}-Week #{current.strftime('%V')}"
          current += 1.week
        end
      end
    end

    def monthly_date_series(start_date, end_date)
      current = start_date.beginning_of_month
      [].tap do |months|
        while current <= end_date
          months << current.strftime("%Y-%m")
          current += 1.month
        end
      end
    end
  end
end
