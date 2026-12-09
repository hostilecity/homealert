require "rails_helper"

RSpec.describe "Event page", type: :request do
  let(:user)  { create(:user) }
  let(:event) { create(:event, event_type: "doorbell_pressed") }

  describe "GET /events/:id" do
    context "when signed in" do
      before { sign_in(user) }

      it "shows the event" do
        get event_path(event)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Doorbell pressed", event.device_name)
      end

      it "shows the snapshot when one is attached" do
        event.snapshot.attach(io: File.open(Rails.root.join("spec/fixtures/files/snapshot.jpg")),
                              filename: "snapshot.jpg", content_type: "image/jpeg")
        get event_path(event)
        expect(response.body).to include("/rails/active_storage/", "Snapshot from #{event.device_name}")
      end

      it "says so when there is no snapshot" do
        get event_path(event)
        expect(response.body).to include("No snapshot for this event.")
      end

      it "sends a removed event back to the dashboard" do
        get event_path(id: 999_999)
        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to eq("That event is no longer available.")
      end

      it "still routes /events/feed to the feed" do
        get events_feed_path(poll: 1, newest_id: 0)
        expect(response).to have_http_status(:no_content)
      end
    end

    context "when not signed in" do
      it "redirects to login" do
        get event_path(event)
        expect(response).to redirect_to(login_path)
      end
    end
  end
end
