class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  before_action :require_authentication

  private

  def require_authentication
    return if current_user

    # Come back here after signing in, e.g. to the event a notification opened.
    session[:return_to] = request.fullpath if request.get? && request.format.html? && !request.xhr?
    redirect_to login_path, alert: "Please sign in to continue."
  end

  # Sessions last a long time (config/initializers/session_store.rb), so the
  # allowlist is checked on every request: removing an address from
  # ALLOWED_EMAILS cuts off its existing sessions too.
  def current_user
    return @current_user if defined?(@current_user)

    user = User.find_by(id: session[:user_id]) if session[:user_id]
    @current_user = (user if user && User.allowed?(user.email))
  end
  helper_method :current_user
end
