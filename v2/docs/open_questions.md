# Open questions for Samuel

These are business decisions, not technical ones. Each has a default already in the schema, so nothing is blocked. Changing a default is usually one line.

1. **When is a deal "won"?**
   Default: contract signed AND first payment (or deposit) succeeded. Alternative: signature alone. This changes won dates, close rates and cycle length. Which did Nomadic Closer use?

2. **Do late cancellations count as no-shows?**
   Default: no. A cancel is a cancel, no matter how late. Many high-ticket teams treat a cancellation less than 24 hours before the call as a no-show. If you want that, show rate gets a stricter version.

3. **Attribution window and conversion point.**
   Default: touches in the 90 days before the opportunity was created. Alternatives: 30 or 60 days, or count touches up to the sale (a closer call is often preceded by more content views). Also: should "direct" be skipped in last-touch (the common "last non-direct touch" rule)?

4. **What goes into CAC?**
   Default: media spend only. A fully loaded CAC adds setter and closer pay and commissions. That needs one more table (rep compensation). Worth it for the portfolio, or keep CAC simple?

5. **Is the path always setter then closer?**
   Default: both calls are expected, but skipping is allowed (a hot lead can book straight with a closer, a setter can close a small deal). Tell me which shortcuts really happened so the synthetic data follows real patterns.

6. **Time zone and currency.**
   Default: business days and months in America/New_York, all money in USD. If the team reported in another zone or sold in several currencies, say so now; it is cheap to change before data exists and painful after.
