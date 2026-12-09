require "rails_helper"

# Real sign-ins through the OAuth callback (no sign_in stub), so the session
# cookie, the allowlist check and the return-to redirect are all exercised.
RSpec.describe "Long-lived sessions", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:email) { "owner@example.com" }

  before do
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid: "google_uid_owner",
      info:     { email: email, name: "Owner", image: nil }
    )
    stub_const("ENV", ENV.to_hash.merge("ALLOWED_EMAILS" => email))
  end

  after do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:google_oauth2] = nil
  end

  def session_cookie_header
    Array(response.headers["Set-Cookie"]).flat_map { |h| h.split("\n") }
         .find { |c| c.start_with?("_homealert_session=") }
  end

  it "keeps the session cookie for 400 days instead of until the app closes" do
    get "/auth/google_oauth2/callback"
    expires = Time.httpdate(session_cookie_header[/expires=([^;]+)/i, 1])
    expect(expires).to be_within(1.minute).of(400.days.from_now)
  end

  it "renews the 400 days on each visit" do
    get "/auth/google_oauth2/callback"
    travel 30.days do
      get root_path
      expect(response).to have_http_status(:ok)
      expires = Time.httpdate(session_cookie_header[/expires=([^;]+)/i, 1])
      expect(expires).to be_within(1.minute).of(400.days.from_now)
    end
  end

  it "signs a session out once its address is removed from ALLOWED_EMAILS" do
    get "/auth/google_oauth2/callback"
    get root_path
    expect(response).to have_http_status(:ok)

    stub_const("ENV", ENV.to_hash.merge("ALLOWED_EMAILS" => "someone-else@example.com"))
    get root_path
    expect(response).to redirect_to(login_path)
  end

  describe "returning to the page that needed a sign-in" do
    let(:event) { create(:event) }

    it "goes to the event a notification opened after signing in" do
      get event_path(event)
      expect(response).to redirect_to(login_path)

      get "/auth/google_oauth2/callback"
      expect(response).to redirect_to(event_path(event))
    end

    it "goes to the dashboard when nothing was pending" do
      get "/auth/google_oauth2/callback"
      expect(response).to redirect_to(root_path)
    end

    it "does not remember background requests such as the feed poll" do
      # Exactly what feed_controller.js sends: fetch() with X-Requested-With
      # and the default Accept: */*.
      get events_feed_path(poll: 1), headers: { "X-Requested-With" => "XMLHttpRequest", "Accept" => "*/*" }
      get "/auth/google_oauth2/callback"
      expect(response).to redirect_to(root_path)
    end
  end
end
