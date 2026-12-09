class PushNotificationJob < ApplicationJob
  queue_as :default

  # Keep an undelivered alert queued at the push service while a phone is
  # offline, but drop it once it is no longer timely.
  TTL_SECONDS = 5.minutes.to_i

  # The VAPID `sub` claim. Apple's push service (web.push.apple.com) rejects a
  # token whose subject isn't a real https: URL or mailto: address — a
  # placeholder such as mailto:…@homealert.local or localhost gets a 403
  # BadJwtToken, so iPhones and iPads silently receive nothing while Chrome
  # and Firefox, which don't check, keep working.
  DEFAULT_VAPID_SUBJECT = "https://security-vm.hostilecity.net".freeze

  def perform(event_id)
    event = Event.find_by(id: event_id)
    return unless event

    vapid_public_key  = ENV["VAPID_PUBLIC_KEY"].presence
    vapid_private_key = ENV["VAPID_PRIVATE_KEY"].presence

    unless vapid_public_key && vapid_private_key
      Rails.logger.error("PushNotificationJob: VAPID_PUBLIC_KEY or VAPID_PRIVATE_KEY not set — skipping dispatch")
      return
    end

    payload = JSON.generate(
      title: notification_title(event),
      body:  event.device_name,
      path:  Rails.application.routes.url_helpers.event_path(event),
      image: snapshot_url(event)
    )

    vapid = {
      subject:     vapid_subject,
      public_key:  vapid_public_key,
      private_key: vapid_private_key
    }

    # A user may have many devices registered; every one of them must be
    # attempted, and a failure on one must never abort delivery to the rest.
    PushSubscription.includes(:user).find_each do |subscription|
      # Removing someone from ALLOWED_EMAILS cuts off their alerts (and the
      # snapshot links in them) as well as their sign-in.
      next unless User.allowed?(subscription.user.email)
      next unless enabled_for?(subscription.user, event.event_type)

      deliver(subscription, payload, vapid, event)
    end
  end

  private

  def vapid_subject
    ENV["VAPID_SUBJECT"].presence || DEFAULT_VAPID_SUBJECT
  end

  def snapshot_url(event)
    return unless event.snapshot.attached?

    # Use the proxy route (serves bytes directly, 200) rather than the
    # default redirect route (302 to the disk-service URL). Some Android
    # push-notification image renderers don't follow the redirect hop the
    # way a normal <img> load or in-page fetch does, which meant the
    # snapshot rendered fine on the dashboard but silently never showed up
    # in the notification itself.
    Rails.application.routes.url_helpers.rails_storage_proxy_path(
      event.snapshot, only_path: true, disposition: "inline"
    )
  end

  def deliver(subscription, payload, vapid, event)
    WebPush.payload_send(
      endpoint: subscription.endpoint,
      message:  payload,
      p256dh:   subscription.p256dh_key,
      auth:     subscription.auth_key,
      vapid:    vapid,
      ttl:      TTL_SECONDS,
      urgency:  "high"
    )
    Rails.logger.info("PushNotificationJob: sent #{event.event_type} to subscription #{subscription.id}")
  rescue WebPush::ExpiredSubscription, WebPush::InvalidSubscription
    Rails.logger.info("PushNotificationJob: removing stale subscription #{subscription.id}")
    subscription.destroy
  rescue WebPush::ResponseError => e
    Rails.logger.error("PushNotificationJob: WebPush response error for subscription #{subscription.id}: #{e.message} (#{e.response&.code})")
    # A push service refusing every send (bad VAPID token, rate limit, outage)
    # is otherwise invisible: the job succeeds and nothing arrives.
    Rails.error.report(e, handled: true, source: "push_notifications", context: {
      subscription_id: subscription.id,
      push_host:       e.host,
      status:          e.response&.code
    })
  rescue WebPush::Error => e
    Rails.logger.error("PushNotificationJob: WebPush error for subscription #{subscription.id}: #{e.message}")
  rescue ArgumentError => e
    Rails.logger.error("PushNotificationJob: invalid VAPID or subscription keys — #{e.message}")
  rescue StandardError => e
    # Log first so subscription.id context is always captured, then re-raise
    # anything that isn't a known network/transport-layer failure so Active Job /
    # Solid Queue can retry or dead-letter the job.
    Rails.logger.error("PushNotificationJob: delivery failed for subscription #{subscription.id}: #{e.class} #{e.message}")

    raise unless e.is_a?(Net::OpenTimeout)     ||
                 e.is_a?(Net::ReadTimeout)      ||
                 e.is_a?(Errno::ECONNREFUSED)   ||
                 e.is_a?(Errno::ECONNRESET)     ||
                 e.is_a?(SocketError)           ||
                 e.is_a?(OpenSSL::SSL::SSLError)
  end

  def enabled_for?(user, event_type)
    @preferences ||= {}
    preference = (@preferences[user.id] ||= NotificationPreference.for_user(user))
    preference.enabled_for?(event_type)
  end

  def notification_title(event)
    case event.event_type
    when "doorbell_pressed" then "Doorbell pressed"
    when "motion_detected"  then "Motion detected"
    when "vpn_login"        then "VPN login"
    else event.event_type.humanize
    end
  end
end
