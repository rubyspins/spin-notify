# Changelog

## 0.1.0

- `SpinNotify::Notifier` renders an event with the app's templates and sends it through the adapter of its channel. A channel is any name with an adapter.
- Adapters for any mail server (`spin_notify/mail`, with `spin-mail`), Resend, LINE (`spin_notify/line`, with `spin-line`), Discord (`spin_notify/discord`, with `spin-cord`) and Telegram bots.
- `spin_notify/later` queues notifications in the app's own transaction with `spin-jobs`, on SQLite and PostgreSQL.
- Outcomes and logs hold no address, token or message text.
