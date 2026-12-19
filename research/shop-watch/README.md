# "Is my shop online?": café test, 2026-12-19

**Question:** should SignalDrop become a monthly service that tells a shop owner when the shop goes offline?

**Status:** dropped by Jesse, 2026-12-19. No owner conversations.

**Result:** not built. At Cafe Meria the alert would have had nothing to say.

- `shop_watch.py` replayed 56,766 check-ins from 6 kiosks, 2026-12-12 to 12-19: 0 outages. The longest quiet spell
  was 99 seconds, at 1:31 a.m. on 12-17. Its self-test catches planted 10-minute outages.
- Order June already had the check-ins, so no new device or server was needed.
- Jesse, as the owner, turned alert emails off on 2026-08-13: "When we are open we are busy, I am not checking my
  fucking emails." Only a fault he can act on and can't already see is worth a message.
- The bad days on record were other things: an expired Square login (2026-07-22), a kiosk with a short menu
  (2026-08-13), and an unexplained slowdown with the internet up (2026-08-15).

**Limits:** one shop, one off-season week. Check-ins are only kept about 7 days, so summer can't be replayed. They prove
the kiosks reach Order June, not that the Square register works.

## Ask five owners (not friends of the idea; ask about the past, don't pitch)

1. When did you last have to stop taking orders or cards? What happened?
2. How did you find out, and were you there?
3. What did you do, and how long did it take?
4. What did it cost you? Have you paid for anything since to stop it happening again?
5. Only then: if something had told you what was broken and what to do, would you pay $15 a month for it, starting now?

**Go on** if at least two of five would pay now. **Stop** otherwise. The product they describe may be "what's broken and
how to fix it", or useful only to owners who are away, rather than an internet alert.
