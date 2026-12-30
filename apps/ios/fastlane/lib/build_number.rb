# frozen_string_literal: true

# Build number rule of the iOS companion: `yyyymmddNNN`, the same shape as the
# Mac app's. The date is the Asia/Shanghai calendar day, so CI numbers and
# numbers from a local build on the same day are in one sequence.
module BuildNumber
  UTC_OFFSET = "+08:00"

  # The first number of the day, or one more than the latest uploaded number
  # when that is higher. App Store Connect rejects a number that does not
  # increase, so the latest uploaded number always wins over the date.
  def self.next(latest:, now: Time.now)
    first_of_day = now.getlocal(UTC_OFFSET).strftime("%Y%m%d").to_i * 1000 + 1
    [first_of_day, latest.to_i + 1].max
  end
end
