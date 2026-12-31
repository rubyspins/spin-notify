# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

- Initial `spin-notify` extraction (`SpinNotify`) with app-supplied templates, explicit required email sender, Resend and Telegram adapters, `NetHTTPTransport` / `FakeTransport`, optional `spin_notify/later` durable queue integration (`spin-jobs` + `spin-off`, handler `spin_notify`, table `spin_notify_deliveries`), RBS signatures, and CRuby + Spinel parity tests.
