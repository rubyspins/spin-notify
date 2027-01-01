# strict: true

# Email through any mail server, with the spin-mail gem.
require "digest"
require "spin_mail"
require_relative "../spin_notify"

module SpinNotify
  # mail is a SpinMail::SMTP, or anything else of spin-mail's with #deliver.
  #
  # A mail server refuses no duplicates: when the connection is lost right before its answer,
  # the retry sends a second copy. Both have the same Message-ID, so some mailboxes show one.
  class MailAdapter
    def initialize(mail, sender:)
      @mail = mail
      @sender = SpinNotify.sender!(sender)
      @domain = SpinMail::Address.parse(sender).domain
    end

    def message_for(notice)
      SpinMail::Message.new(
        from: @sender,
        to: SpinNotify.address!("to", notice.to),
        subject: notice.subject,
        text: notice.text,
        html: notice.html,
        message_id: "#{Digest::SHA256.hexdigest(notice.key)[0, 32]}@#{@domain}"
      )
    end

    def deliver(notice)
      id = @mail.deliver(message_for(notice)) # strict: allow a delivery of spin-mail's, or the app's own
      Outcome.new("accepted", "sent", provider_id: id.to_s)
    rescue SpinMail::PermanentError
      Outcome.new("permanent", "refused")
    rescue SpinMail::RelayError
      Outcome.new("transient", "no_mail_server")
    rescue SpinMail::TemporaryError
      Outcome.new("transient", "try_later")
    end
  end
end
