require "test_helper"

class PlanSubmissionConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "two simultaneous posts of each browser form share one committed result" do
    owner = User.create!(email_address: "race-#{SecureRandom.hex}@example.test", password: "password")
    source = PlanLifecycle.create_plan(owner, name: "Original")
    clients = Array.new(2) { open_session { |client| client.sign_in_as(owner) } }
    [ [ users_budgets_path, users_budgets_path ],
      [ settings_users_budget_path(source.public_id), fresh_start_users_budget_path(source.public_id) ] ].each do |form, path|
      clients.first.get form
      token = clients.first.response.parsed_body.at_css("input[name=plan_intent]")["value"]
      ready = Queue.new
      start = Queue.new
      assert_difference [ -> { Budget.uncached { Budget.count } }, -> { PlanSubmission.uncached { PlanSubmission.count } } ], 1 do
        threads = clients.map do |client|
          Thread.new do
            ready << true
            start.pop
            client.post path, params: { plan_intent: token, budget: { name: "Twin" } }
            [ client.response.status, client.response.location ]
          end
        end
        clients.size.times { ready.pop }
        clients.size.times { start << true }
        responses = threads.map(&:value)
        assert_equal [ 302, users_budget_url(owner.budgets.order(:id).last.public_id) ], responses.uniq.sole
      end
    end
    assert_equal 2, owner.budgets.where(name: "Twin").count
  ensure
    if owner
      PlanSubmission.where(result_public_id: owner.budgets.select(:public_id)).delete_all
      owner.destroy!
    end
  end
end
