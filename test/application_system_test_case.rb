require "test_helper"

Capybara.enable_aria_label = true

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ]

  def after_teardown
    # A fresh browser isolates tests and avoids Capybara 3.40's wildcard-origin
    # storage reset, which current Chrome versions reject.
    Capybara.current_session.driver.quit
    super
  end
end
