# SignalDrop release log

Every App Store submission of SignalDrop, what it changed and why. Read this before changing the name, subtitle,
keywords or screenshots, and before any submission. The App Store conduct gate
(`~/.claude/scripts/asc-conduct-preflight.py`) will not pass a version without its entry below.

## The direction

SignalDrop is a small Mac menu bar app that tells you when your connection drops and keeps an accurate record you can
show your internet provider. The record is the product: an outage that didn't happen, or a wrong cause, is the most
serious kind of bug. Paid once, no account, no data collected.

## The name and subtitle, over time

| From | Name | Subtitle |
|---|---|---|
| by 1.3.0 (live 2026-12-19) | SignalDrop - WiFi Monitor | Catch WiFi drops. Prove it. |

The subtitle has been the same since 1.0.2 (2026-05-11). The app was called Dropout in development and renamed on
2026-03-26. A subtitle change was proposed on 2026-06-07 (`_aso/DELIVERY-2026-06-07.md`) and not used.

## 1.3.1

**What changes:** false outages are gone from the record. Switching networks or waking the Mac no longer logs an
internet outage, time asleep is no longer counted as downtime, and the provider is only suspected when the Mac had a
working route and the internet still didn't answer. Also carries the privacy manifest and Apple's new age-rating
answers (due 2027-01-12).

**Why:** the app's own log from 2026-09-25 to 10-02 showed repeated 0 to 15 second "outages" around network switches,
and "ISP outage suspected" on some of them. That undercuts the receipt, which is what people buy the app for.

**Listing:** name, subtitle, keywords, description, screenshots and price unchanged.

## 1.3.0

Ethernet outages, requested by a customer with an Ethernet-only Mac mini. Submitted 2026-09-29. Earlier versions are
in `CHANGELOG.md`.
