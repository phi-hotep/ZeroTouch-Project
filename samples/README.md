# Roster CSV

`employees-template.csv` is the roster format for roster sync
(`POST /bulk-import`, or `Get-ZtProvisioningPlan -Path` locally).

The file is the **full roster**: everyone who should have a managed account.
A managed user missing from the file is planned as a leaver.

| Column | Required | Notes |
|---|---|---|
| `employeeId` | Yes | Stable match key, unique in the file. Never matched on name or UPN. |
| `givenName` | Yes | |
| `surname` | Yes | |
| `department` | Yes | Must be a key of `departments` in `engine/config.json` (exact match) |
| `jobTitle` | No | |
| `usageLocation` | Yes | Two-letter ISO country code (needed for license assignment) |
| `managerEmployeeId` | No | `employeeId` of the manager, in this file or already managed |
| `startDate` | No | ISO date, `yyyy-MM-dd` |
| `userType` | No | Only `Member` is accepted. Guests are out of scope. |

Rows are validated server-side. An invalid row becomes an `Error` row in the
plan, and apply refuses to run while any `Error` row exists.

A user is managed (in scope) only when `employeeId` is set **and**
`employeeType` is `ZeroTouch`. Everyone else (admins, service accounts, guests,
rooms) is never planned for, modified or reported as a leaver.
