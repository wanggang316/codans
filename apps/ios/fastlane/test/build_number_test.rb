# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/build_number"

class BuildNumberTest < Minitest::Test
  NOON = Time.new(2026, 12, 3, 12, 0, 0, "+08:00")

  def test_first_build_of_the_day
    assert_equal 20_261_203_001, BuildNumber.next(latest: 20_261_202_004, now: NOON)
  end

  def test_later_build_of_the_same_day
    assert_equal 20_261_203_002, BuildNumber.next(latest: 20_261_203_001, now: NOON)
  end

  def test_no_uploaded_build
    assert_equal 20_261_203_001, BuildNumber.next(latest: 0, now: NOON)
  end

  def test_latest_number_ahead_of_the_date_wins
    assert_equal 20_261_204_002, BuildNumber.next(latest: 20_261_204_001, now: NOON)
  end

  def test_day_is_the_shanghai_calendar_day
    late_utc = Time.utc(2026, 12, 3, 17, 30, 0)
    assert_equal 20_261_204_001, BuildNumber.next(latest: 20_261_203_001, now: late_utc)
  end
end
