module Users
  # Preview of a CSV import into one account. It reads the chosen file, runs it
  # through CsvImport and shows every row with its status and reason. It writes
  # nothing itself: it keeps the file as an ImportDraft so the confirm step
  # (ImportConfirmsController) can write what the preview showed.
  # Every lookup is scoped to the current user's plan; other ids are a 404.
  class ImportPreviewsController < ApplicationController
    layout "app_shell"

    before_action :set_budget
    before_action :set_account

    def create
      @settings = {
        date_format: CsvImport::DATE_FORMATS.key?(params[:date_format].to_s.to_sym) ? params[:date_format].to_s.to_sym : :iso,
        amount_format: params[:amount_format].to_s == "comma" ? :comma : :point,
        no_header: params[:no_header] == "1",
        swap: params[:swap] == "1",
        include_before_start: params[:include_before_start] != "0",
        overrides: column_overrides
      }
      file = params[:file]
      if !file.is_a?(ActionDispatch::Http::UploadedFile) || file.size.zero?
        @result = CsvImport::Result.new(rows: [], problems: [ CsvImport::Problem.new(nil, "Choose a file") ], mapping: {})
        return render :show, status: :unprocessable_entity
      end
      if file.size > CsvImport::MAX_BYTES
        @result = CsvImport::Result.new(rows: [], problems: [ CsvImport::Problem.new(nil, "The file is larger than #{CsvImport::MAX_BYTES} bytes and was not read") ], mapping: {})
        return render :show, status: :unprocessable_entity
      end
      @filename = File.basename(file.original_filename.to_s)
      data = file.read.to_s
      file_problems = []
      if BankFileImport.bank_file?(@filename, data.dup.force_encoding(Encoding::UTF_8).scrub)
        # QIF, OFX and QFX are read into CSV text first, so the preview, the stored draft and the
        # confirm step all work on the same rows. The converted text always has a header and signed amounts.
        converted = BankFileImport.convert(data.dup.force_encoding(Encoding::UTF_8).scrub, filename: @filename, date_format: @settings[:date_format])
        file_problems = converted.problems
        data = converted.csv
        @settings = @settings.merge(date_format: :iso, amount_format: :point, no_header: false, swap: @settings[:swap], overrides: {})
      end
      @result = CsvImport.plan(data, account: @account, **@settings)
      @result.problems.unshift(*file_problems)
      @header = @settings[:no_header] ? nil : CsvImport.records(data.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF")).first
      ImportDraft.purge_stale!
      if @result.rows.any? { |row| %i[new matched].include?(row.status) }
        @draft = ImportDraft.create!(user: Current.user, budget: @budget, account: @account, filename: @filename, data: data.dup.force_encoding(Encoding::UTF_8).scrub, settings_json: @settings.to_json)
        @digest = CsvImportCommit.digest(@result)
      end
      render :show
    end

    private
      # Column choices: blank is automatic, "none" leaves an optional field out, a
      # number is a 1-based column. Anything else is ignored. [engineering]
      def column_overrides
        CsvImport::OVERRIDE_FIELDS.each_with_object({}) do |field, chosen|
          value = params["column_#{field}"].to_s
          if value == "none" && field != :date
            chosen[field] = :none
          elsif value.match?(/\A[1-9]\d{0,2}\z/)
            chosen[field] = value.to_i - 1
          end
        end
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      def milliunits_text(value)
        amount = value.to_i
        format("%s$%s", amount.negative? ? "-" : "", ActiveSupport::NumberHelper.number_to_delimited(format("%.2f", amount.abs / 1000.0)))
      end
      helper_method :milliunits_text
  end
end
