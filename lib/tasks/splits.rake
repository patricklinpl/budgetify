namespace :splits do
  desc "Read-only: list stored splits whose lines do not add up to the row (#457). Prints public ids only; changes nothing."
  task check: :environment do
    found = 0
    Budget.find_each do |plan|
      plan.transactions.unbalanced_splits.order(:id).each do |row|
        found += 1
        puts "plan=#{plan.public_id} row=#{row.public_id} row_amount=#{row.amount} lines_sum=#{row.lines_sum.to_i}"
      end
    end
    puts "#{found} split(s) whose lines do not add up"
  end
end
