# Lab 35 solutions

**Spoilers.** Try each ticket first. The point is the investigation, not the answer.

In every scenario, `gpresult /r /scope computer` on APP01 lists Corp Server Baseline under the GPOs that were filtered out, with the reason **Denied (WMI Filter)**. The work is finding out *why* the filter is false.

---

## Scenario 1 — Filter pinned to an old OS version

**Cause:** The filter is `... WHERE Version LIKE "10.0.17763%" AND ProductType = "3"`. Version 10.0.17763 is Windows Server 2019. APP01 runs Windows Server 2022 (10.0.20348), so the query returns nothing.

**Evidence:** On APP01, `Get-CimInstance Win32_OperatingSystem | Select Caption, Version, ProductType` shows 10.0.20348. Running the filter's query returns nothing.

**Fix:** In GPMC › WMI Filters › Member servers only, edit the query to drop the version check: `SELECT * FROM Win32_OperatingSystem WHERE ProductType = "3"`.

**Rule:** Version-pinned filters silently exclude every new OS release. Filter on what you actually mean.

---

## Scenario 2 — Filter copied from workstations

**Cause:** The query checks `ProductType = "1"`, which means workstations. No server matches.

**Fix:** Change it to `ProductType = "3"`. Don't remove the filter, and don't use `ProductType <> "1"`: that also matches domain controllers (2), and Verify checks that DCs stay out.

**Rule:** ProductType is 1 for workstations, 2 for domain controllers, 3 for member servers.

---

## Scenario 3 — Typo in the class name

**Cause:** The query says `Win32_OperatingSytem`, missing an "s". A query that errors doesn't match anything, so the filter is false on every computer.

**Evidence:** Running the query on APP01 fails with **Invalid class**.

**Fix:** Correct the class name to `Win32_OperatingSystem`.

**Rule:** Always test a WMI filter's query on a target computer with `Get-CimInstance -Query` before attaching it. GPMC doesn't check the query for you.
