require "rails_helper"

RSpec.describe PushNotificationJob, type: :job do
  include ActiveJob::TestHelper

  let(:user)         { create(:user) }
  let(:event)        { create(:event, event_type: "doorbell_pressed") }
  let(:subscription) { create(:push_subscription, user: user) }

  let(:vapid_public_key)  { "BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U" }
  let(:vapid_private_key) { "uDNx84zULEqph71mqea6GneldZCVVhOEct3FxMnXPSg" }

  before do
    allow(ENV).to receive(:fetch).and_call_original
    stub_const("ENV", ENV.to_hash.merge(
      "VAPID_PUBLIC_KEY"  => vapid_public_key,
      "VAPID_PRIVATE_KEY" => vapid_private_key
    ))
    allow(WebPush).to receive(:payload_send).and_return(nil)
    # Every user here is allowed unless a test says otherwise.
    allow(User).to receive(:allowed?).and_return(true)
    subscription # ensure the subscription record is persisted
  end

  # ------------------------------------------------------------------ #
  # Early-exit: event not found                                          #
  # ------------------------------------------------------------------ #
  describe "when the event does not exist" do
    it "returns early without sending any push notifications" do
      described_class.perform_now(999_999)
      expect(WebPush).not_to have_received(:payload_send)
    end
  end

  # ------------------------------------------------------------------ #
  # Early-exit: VAPID keys not configured                                #
  # ------------------------------------------------------------------ #
  describe "when VAPID keys are not set" do
    before do
      stub_const("ENV", ENV.to_hash.merge(
        "VAPID_PUBLIC_KEY"  => nil,
        "VAPID_PRIVATE_KEY" => nil
      ))
    end

    it "returns early without sending any push notifications" do
      described_class.perform_now(event.id)
      expect(WebPush).not_to have_received(:payload_send)
    end

    it "logs an error" do
      expect(Rails.logger).to receive(:error).with(/VAPID_PUBLIC_KEY or VAPID_PRIVATE_KEY not set/)
      described_class.perform_now(event.id)
    end
  end

  describe "when VAPID public key is blank" do
    before do
      stub_const("ENV", ENV.to_hash.merge(
        "VAPID_PUBLIC_KEY"  => "",
        "VAPID_PRIVATE_KEY" => vapid_private_key
      ))
    end

    it "returns early" do
      described_class.perform_now(event.id)
      expect(WebPush).not_to have_received(:payload_send)
    end
  end

  # ------------------------------------------------------------------ #
  # Sending notifications                                                #
  # ------------------------------------------------------------------ #
  describe "when everything is configured correctly" do
    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }

    it "sends a push notification to each subscriber" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send).once
    end

    it "passes the correct endpoint to WebPush" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send)
        .with(hash_including(endpoint: subscription.endpoint))
    end

    it "passes the correct p256dh key" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send)
        .with(hash_including(p256dh: subscription.p256dh_key))
    end

    it "passes the correct auth key" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send)
        .with(hash_including(auth: subscription.auth_key))
    end

    it "includes a JSON payload with the notification title" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        parsed = JSON.parse(args[:message])
        expect(parsed["title"]).to eq("Doorbell pressed")
      end
    end

    it "includes the device name in the payload body" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        parsed = JSON.parse(args[:message])
        expect(parsed["body"]).to eq(event.device_name)
      end
    end

    it "links the notification to the event's own page" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        expect(JSON.parse(args[:message])["path"]).to eq("/events/#{event.id}")
      end
    end

    it "omits the image field when the event has no snapshot attached" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        parsed = JSON.parse(args[:message])
        expect(parsed["image"]).to be_nil
      end
    end
  end

  # ------------------------------------------------------------------ #
  # Snapshot image payload                                               #
  # ------------------------------------------------------------------ #
  describe "when the event has a snapshot attached" do
    before do
      create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true)
      event.snapshot.attach(
        io: File.open(Rails.root.join("spec/fixtures/files/snapshot.jpg")),
        filename: "snapshot.jpg",
        content_type: "image/jpeg"
      )
    end

    it "includes a path to the snapshot in the image field" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        parsed = JSON.parse(args[:message])
        expect(parsed["image"]).to include("/rails/active_storage/")
      end
    end
  end

  # ------------------------------------------------------------------ #
  # Preference filtering                                                 #
  # ------------------------------------------------------------------ #
  describe "when the subscriber has doorbell notifications disabled" do
    before { create(:notification_preference, user: user, doorbell_pressed: false, motion_detected: true) }

    it "skips that subscriber for a doorbell_pressed event" do
      described_class.perform_now(event.id)
      expect(WebPush).not_to have_received(:payload_send)
    end
  end

  describe "when the subscriber has motion notifications disabled" do
    let(:event) { create(:event, event_type: "motion_detected") }

    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: false) }

    it "skips that subscriber for a motion_detected event" do
      described_class.perform_now(event.id)
      expect(WebPush).not_to have_received(:payload_send)
    end
  end

  describe "when a subscriber is no longer in ALLOWED_EMAILS" do
    let(:removed) { create(:user) }

    before do
      create(:push_subscription, user: removed)
      create(:notification_preference, user: user,    doorbell_pressed: true, motion_detected: true)
      create(:notification_preference, user: removed, doorbell_pressed: true, motion_detected: true)
      stub_const("ENV", ENV.to_hash.merge(
        "VAPID_PUBLIC_KEY" => vapid_public_key, "VAPID_PRIVATE_KEY" => vapid_private_key,
        "ALLOWED_EMAILS"   => user.email
      ))
      allow(User).to receive(:allowed?).and_call_original
    end

    it "sends to allowed users only" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send).once
      expect(WebPush).to have_received(:payload_send).with(hash_including(endpoint: subscription.endpoint))
    end
  end

  describe "with multiple subscribers" do
    let(:user2)  { create(:user) }
    let!(:sub2)  { create(:push_subscription, user: user2) }

    before do
      create(:notification_preference, user: user,  doorbell_pressed: true,  motion_detected: true)
      create(:notification_preference, user: user2, doorbell_pressed: false, motion_detected: true)
    end

    it "sends only to subscribers with the preference enabled" do
      described_class.perform_now(event.id)
      # user has doorbell enabled; user2 does not
      expect(WebPush).to have_received(:payload_send).once
    end
  end

  # ------------------------------------------------------------------ #
  # Multiple devices for a single user                                   #
  # ------------------------------------------------------------------ #
  describe "when one user has several devices" do
    let!(:laptop) { create(:push_subscription, user: user, device_label: "Chrome on macOS") }
    let!(:phone)  { create(:push_subscription, user: user, device_label: "Safari on iPhone") }

    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }

    it "sends to every device the user has registered" do
      described_class.perform_now(event.id)
      # the shared `subscription` plus the two devices created here
      expect(WebPush).to have_received(:payload_send).exactly(3).times
    end

    it "targets each device endpoint" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send).with(hash_including(endpoint: laptop.endpoint))
      expect(WebPush).to have_received(:payload_send).with(hash_including(endpoint: phone.endpoint))
    end

    it "still delivers to the remaining devices when one endpoint fails" do
      allow(WebPush).to receive(:payload_send)
        .with(hash_including(endpoint: laptop.endpoint))
        .and_raise(Net::ReadTimeout)

      described_class.perform_now(event.id)

      expect(WebPush).to have_received(:payload_send).with(hash_including(endpoint: phone.endpoint))
    end

    it "does not remove a device that merely timed out" do
      allow(WebPush).to receive(:payload_send).and_raise(Net::ReadTimeout)
      expect { described_class.perform_now(event.id) }.not_to change(PushSubscription, :count)
    end

    it "looks the notification preference up once per user" do
      allow(NotificationPreference).to receive(:for_user).and_call_original
      described_class.perform_now(event.id)
      expect(NotificationPreference).to have_received(:for_user).once
    end
  end

  # ------------------------------------------------------------------ #
  # VAPID subject                                                        #
  # ------------------------------------------------------------------ #
  describe "VAPID subject" do
    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }

    def sent_subject
      subject = nil
      expect(WebPush).to have_received(:payload_send) { |args| subject = args[:vapid][:subject] }
      subject
    end

    it "defaults to a real https URL, which Apple's push service accepts" do
      described_class.perform_now(event.id)
      expect(sent_subject).to eq(described_class::DEFAULT_VAPID_SUBJECT)
      expect(URI.parse(sent_subject).scheme).to eq("https")
    end

    it "uses VAPID_SUBJECT when it is set" do
      stub_const("ENV", ENV.to_hash.merge("VAPID_SUBJECT" => "mailto:ops@hostilecity.net"))
      described_class.perform_now(event.id)
      expect(sent_subject).to eq("mailto:ops@hostilecity.net")
    end
  end

  # ------------------------------------------------------------------ #
  # Delivery options                                                     #
  # ------------------------------------------------------------------ #
  describe "delivery options" do
    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }

    it "sets a ttl so alerts survive a briefly offline device" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send)
        .with(hash_including(ttl: described_class::TTL_SECONDS))
    end

    it "sends with high urgency" do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send).with(hash_including(urgency: "high"))
    end
  end

  # ------------------------------------------------------------------ #
  # Error handling                                                       #
  # ------------------------------------------------------------------ #
  shared_context "with preference enabled" do
    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }
  end

  describe "when WebPush raises ExpiredSubscription" do
    include_context "with preference enabled"

    # WebPush::ExpiredSubscription inherits from WebPush::ResponseError and requires
    # two constructor arguments (response, host). Build a proper instance to raise.
    let(:stale_response) { double("response", code: "410", body: "expired") }
    let(:expired_error)  { WebPush::ExpiredSubscription.new(stale_response, "https://push.example.com") }

    before do
      allow(WebPush).to receive(:payload_send).and_raise(expired_error)
    end

    it "destroys the subscription" do
      expect { described_class.perform_now(event.id) }
        .to change(PushSubscription, :count).by(-1)
    end

    it "does not re-raise the error" do
      expect { described_class.perform_now(event.id) }.not_to raise_error
    end

    it "does not report it, since an expired subscription is routine" do
      allow(Rails.error).to receive(:report)
      described_class.perform_now(event.id)
      expect(Rails.error).not_to have_received(:report)
    end
  end

  describe "when WebPush raises InvalidSubscription" do
    include_context "with preference enabled"

    let(:invalid_response) { double("response", code: "404", body: "not found") }
    let(:invalid_error)    { WebPush::InvalidSubscription.new(invalid_response, "https://push.example.com") }

    before do
      allow(WebPush).to receive(:payload_send).and_raise(invalid_error)
    end

    it "destroys the subscription" do
      expect { described_class.perform_now(event.id) }
        .to change(PushSubscription, :count).by(-1)
    end

    it "does not re-raise the error" do
      expect { described_class.perform_now(event.id) }.not_to raise_error
    end
  end

  describe "when WebPush raises ResponseError" do
    include_context "with preference enabled"

    # WebPush::ResponseError#initialize calls response.body, so the double must respond to it
    let(:fake_response) { double("response", code: "410", body: "Gone") }
    let(:error)         { WebPush::ResponseError.new(fake_response, "https://example.com") }

    before do
      subscription
      allow(WebPush).to receive(:payload_send).and_raise(error)
    end

    it "logs an error" do
      expect(Rails.logger).to receive(:error).with(/WebPush response error/)
      described_class.perform_now(event.id)
    end

    it "does not re-raise the error" do
      expect { described_class.perform_now(event.id) }.not_to raise_error
    end

    it "does not destroy the subscription" do
      expect { described_class.perform_now(event.id) }
        .not_to change(PushSubscription, :count)
    end
  end

  describe "when the push service rejects the VAPID token (Apple 403 BadJwtToken)" do
    include_context "with preference enabled"

    let(:forbidden) { double("response", code: "403", body: '{"reason":"BadJwtToken"}') }

    before do
      subscription.update!(endpoint: "https://web.push.apple.com/QEbP-example")
      allow(WebPush).to receive(:payload_send).and_raise(WebPush::Unauthorized.new(forbidden, "web.push.apple.com"))
      allow(Rails.error).to receive(:report).and_call_original
    end

    it "reports the error to the error tracker (Rails.error, Sentry when it is set up)" do
      described_class.perform_now(event.id)
      expect(Rails.error).to have_received(:report).with(
        kind_of(WebPush::Unauthorized),
        hash_including(handled: true, source: "push_notifications",
                       context: hash_including(subscription_id: subscription.id, push_host: "web.push.apple.com", status: "403"))
      )
    end

    it "keeps the subscription, since the fault is on the server side" do
      expect { described_class.perform_now(event.id) }.not_to change(PushSubscription, :count)
    end
  end

  describe "when WebPush raises WebPush::Error" do
    include_context "with preference enabled"

    before do
      subscription
      allow(WebPush).to receive(:payload_send).and_raise(WebPush::Error, "generic error")
    end

    it "logs an error" do
      expect(Rails.logger).to receive(:error).with(/WebPush error/)
      described_class.perform_now(event.id)
    end

    it "does not re-raise the error" do
      expect { described_class.perform_now(event.id) }.not_to raise_error
    end
  end

  describe "when WebPush raises ArgumentError" do
    include_context "with preference enabled"

    before do
      subscription
      allow(WebPush).to receive(:payload_send).and_raise(ArgumentError, "bad keys")
    end

    it "logs an error" do
      expect(Rails.logger).to receive(:error).with(/invalid VAPID or subscription keys/i)
      described_class.perform_now(event.id)
    end

    it "does not re-raise the error" do
      expect { described_class.perform_now(event.id) }.not_to raise_error
    end
  end

  # ------------------------------------------------------------------ #
  # notification_title helper                                            #
  # ------------------------------------------------------------------ #
  describe "notification title" do
    before { create(:notification_preference, user: user, doorbell_pressed: true, motion_detected: true) }

    it 'uses "Doorbell pressed" for doorbell_pressed events' do
      described_class.perform_now(event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        expect(JSON.parse(args[:message])["title"]).to eq("Doorbell pressed")
      end
    end

    it 'uses "Motion detected" for motion_detected events' do
      motion_event = create(:event, event_type: "motion_detected")
      described_class.perform_now(motion_event.id)
      expect(WebPush).to have_received(:payload_send) do |args|
        expect(JSON.parse(args[:message])["title"]).to eq("Motion detected")
      end
    end
  end
end
