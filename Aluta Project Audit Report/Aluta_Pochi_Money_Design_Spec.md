# Aluta — "Pochi" Money Design Spec
**Personal pot, shared pots (Our Space, family, business), Michango and self-reflection — built into Aluta.**
Companion to: *Aluta Aura — Brand Strategy* and *Aluta Friend List & Our Space Design Spec*.
Source of the working code: Coin Diary (D:\CoinDiary) — its readers move into a shared package.
Status: agreed design, reviewed for consistency (rev. 2), ready to build. Date: 4 December 2026. Owner: Anesius Mutagwaba.

---

## Decisions, 4 Dec 2026 (rev. 3, from Anesius — these override anything below)
- **Names:** personal = **My Wallet Diary** (4th layer: Harmony · Circle · Glow · Wallet Diary). Shared = **Our Wallet Diary** everywhere ("pot" and "Pochi Yetu" below mean an Our Wallet Diary).
- **In a group (Circle):** Our Wallet Diary is a function in the **group menu**. It is **off until a group admin turns it on**.
- **Who is in (hybrid):** when an admin turns it on, every member is in. A member who doesn't share the fund's aim can **leave** it (or an admin removes them): they get no wallet notifications, and the group menu shows Our Wallet Diary **greyed out** for them.
- **Re-joining:** tapping the greyed entry offers an **official request to join**. The admin and every current Our Wallet Diary member see it as a poll; it is accepted only when **all** current members say yes. Any "no" declines; no answer by 14 days → expires (never auto-approved). New groups members after activation join the same way.
- **Who decides a request:** every member who is in at the time — someone accepted meanwhile gets a say, someone who left no longer counts. Members whose Aluta is too old to show the wallet (before build 29) are skipped so they can't stall it, and get no wallet pushes.
- **How a request ended is always told:** accepted, declined, or ran out of time after 14 days — once, to the requester and to the members (an hourly check catches the ones time decided; a request decided because the last undecided member left is told too).
- **Who fixes an entry:** only the person who added it can correct or cancel it (once — a later fix corrects the newer one). Anyone else disagrees through the ✓ ("I don't agree") or asks the author; nobody crosses out someone else's entry.
- **Always sealed:** the server refuses a wallet entry that isn't sealed ("🔒s1.…"), so it never holds an amount or a note.
- **Asking again:** one new join request a day per person, so a declined or withdrawn request can't keep pinging everyone.
- **Posting (v1):** every member posts, counted at once (family style). An entry that puts a debt on another member still needs that member's ✓.
- **In a 1:1 chat (added 6 Dec 2026):** the chat's ⋯ menu has Our Wallet Diary too. One wallet per pair of people:
  - bonded partners: it IS their Our Space wallet (same entries, always on);
  - two friends who aren't bonded: shown but not active until **both agree** (one proposes, the other agrees or says "not now" — then a day before asking again). Either can turn it off for both; turning it on again needs both again; nothing recorded is lost. If they later bond, that same wallet becomes their Our Space wallet.
- **A friend or partner on an older Aluta:** the wallet offers "Invite them to update". Their app, however old, shows Aluta's update card with the reason ("alice invited you to Our Wallet Diary — update Aluta to start it together") and what the feature is — a small promotion of it. One per version per pair; it counts as the proposal, and the inviter hears when they've updated.
- **Group members on an older Aluta:** turning the wallet on invites them all to update automatically (the admin is told how many); the wallet shows who can't see it yet and who's been invited, with "Invite them to update" for the rest. Their Aluta shows the update card: "alice turned on Our Wallet Diary in <group> — update Aluta to see it" (never a sealed group name). One invitation per person per version, from whoever in the group sends it first.
- **Kept apart from chat:** wallet entries never appear as chat bubbles or digest cards; the group chat stays chat only. Tapping Our Wallet Diary opens its **own screen inside that group**.
- **Nobody is pulled in:** one member opening the screen does not open it for anyone else.
- **Notifications:** every entry a member posts notifies the other members; tapping it opens that group's Our Wallet Diary directly. (Aura rule still applies: what someone did, never streaks or guilt.)
- **In Our Space (Harmony):** Our Wallet Diary is one more dedicated function, opened like Our Diary and Our Playlist.
- Replaces §7.2's "daily digest card in the chat" and §12 step 5's "money card in chats".

---

## 0. The rule this feature obeys
The Aura test applies unchanged: *does it make someone feel closer, safer, or more in sync with their people?*
Money handled openly between people who chose each other builds trust. Money used to watch or control someone breaks it. Every rule below protects the first and blocks the second.

**Promise extended:** *"Not even Aluta can see your family's money."* Amounts, names and notes travel sealed, like group polls (`seal_polls.dart` / `polls.py`).

**Legal position (Tanzania):** Aluta is a **record book only**. It never holds, sends or moves money, so it stays outside payment-service licensing under the National Payment Systems Act, 2015. ⚖️ Confirm with an advocate before launch (see §11).

---

## 1. Pots
| Pot | Who sees it | Notes |
|---|---|---|
| **My Pochi** (personal) | Only the owner, sealed to their own key | Today's Coin Diary: wallets, SMS, receipts, statements, budgets, reflection |
| **Our Space pot** | The bond (2 people) | A tab in Our Space ("Pochi Yetu") |
| **Group pots** | Members of that pot | Family, business, Michango, (later) Vikoba |

### 1.1 Pot templates (set roles, categories and rules automatically)
Couple · Family · Business partners · Sole-owner business · Michango · Vikoba (v2).

---

## 2. Entries and purposes
An entry is one money event posted in one pot, sealed with the pot's key as a new message type `money` (same pattern as polls; older app versions get the compat note).

Sealed payload (sketch):
```
{ id, pot, amount, currency, dir: in|out (relative to the pot),
  purpose, category, note, ref, occurred_at, source: sms|receipt|typed|import,
  by: poster, member: tagged member?, wallet: pot wallet | "own pocket",
  status: posted|pending_approval|approved|declined|disputed,
  corrects: entry id? }
```

| Purpose | In the pot | Echo in the tagged member's My Pochi |
|---|---|---|
| Expense (pot money) | Out | none |
| Advance (member paid from own wallet) | Expense; pot owes member | Out of member's wallet — "Paid for <pot>, to be refunded" (not spending) |
| Refund | Out; pot's debt to member falls | In — "Refund from <pot>" (not income); clears the advance |
| Contribution | In from member | Spending — "Contribution to <pot>" |
| Held for pot | In; member owes pot | In — "Holding for <pot>" (not income) |
| Handover | Member's debt to pot falls | Out — clears the holding |
| Loan to member | Out; member owes pot | "Borrowed from <pot>" + a Debt |
| Repayment | In; member's debt falls | Out — repays the Debt |

Member ↔ pot balances are automatic Debts ("Family owes me 450k").

---

## 3. Echoes (pot → personal, never the other way)
1. When an entry involves a member, **that member's own phone** opens it and writes a matching entry into My Pochi.
2. **Tag detection, in order:** recipient/sender phone number in the SMS matches a member's verified number → name match → poster's own wallet (Advance) → open balances (pot owes X ⇒ Refund; X owes pot ⇒ Repayment) → `@name` typed in the note.
3. The sender sees one row of chips before sending, preset to the best guess (e.g. **Refund · Loan · Gift**).
4. **Confirmation:** echoes arrive as **"To confirm"** and do not count until ✓. Each member may switch on **"Auto-accept from this pot"** for refunds, contributions and expenses. Entries that put a debt **on** the member (loan to them, money held for the pot) always need ✓.
5. Rejecting marks the pot entry "not confirmed" quietly for the admin.
6. The member's own SMS for the same transfer **merges** with the echo (amount ± 1 day, reference, counterparty) — no duplicates.
7. Edits/deletions of the pot entry update the echo; a short notice if it was already confirmed.
8. Personal → pot only by the member's action ("Post to <pot>").

---

## 4. Pot wallets
- A pot may list wallets (family M-Pesa, company CRDB), each with a **named holder member**. Aluta only records; it never moves money.
- Show only the **last 4 digits** of account numbers inside pots. (Michango payment numbers that the committee deliberately publishes are the exception — §7.)
- Pots without wallets work fully: everything is "own pocket" (Advance).

---

## 5. Who can post and approve
**Fairness rule for every pot:** you may always *submit* what you did with your own money; an entry that creates an obligation on another member needs that member's ✓. In couple and family pots a submission is posted at once; in business pots every submission (including a member's own advance, i.e. a reimbursement claim) is a **request** that follows the approval rules below.

| Pot type | Posting | Approval |
|---|---|---|
| Couple / Our Space | Both equally | none |
| Family | Every member | Refunds/loans to a member come from an admin or the holder of the paying wallet; the member confirms |
| Sole-owner business | Members submit **requests** only | Owner approves everything; optional manager may approve up to a limit the owner sets |
| Partners business | Members and partners submit | **Every partner must sign**; any "no" declines; a partner's request for money to themselves needs all *other* partners; optional petty-cash limit only if all partners agree; weighted-share approval (> X %) only if all partners agree to switch; a partner who will be away may name another partner as **proxy** for a set period (recorded, revocable) so requests don't stall |

**Request lifecycle:** Submitted → Waiting (n of m signatures) → Approved / Declined / Expired (default 14 days; never auto-approve) → Paid (holder attaches SMS/receipt) → Closed (echo sent).

**For every pot:**
- Changing the rules (members, shares, limits, closing) needs the same approval as the rules themselves.
- Approvals are signed with each person's device key and kept in history (who, when, which device).
- Nothing is deleted — mistakes are fixed with correcting entries.
- Business pots keep records **5 years** with export (TRA record-keeping).
- ⚖️ In-app approvals are internal records; formal company resolutions (board minutes, BRELA) still follow the legal process.

---

## 6. Safety and privacy
- **Leave any time**, no permission needed. You keep your echoes; the pot keeps the shared history; your personal pot is never exposed.
- Members see only what was posted to the pot — never anyone's personal pot or other pots.
- Hide amounts (👁) works per person.
- **Disputes:** "I don't agree" + reason; stays visible in history until resolved.
- **Succession:** a pot can name a successor admin; a departed member's personal pot is never opened.
- Notifications follow the Aura rule — only when a person did something for you ("Family refunded you 450k"). No streaks, no guilt.

---

## 7. Michango (v1) — including people not on Aluta
### 7.1 Setup
- The treasurer (mweka hazina) creates a **Michango pot**: event name, date, target, payment channels (NMB, M-Pesa, HaloPesa numbers — the pot's wallets, held by the treasurer), committee members.
- **Import the existing WhatsApp list:** paste it; Aluta reads `N. Name amount/= 🅿️paid/= ✅` into pledges (pledged, paid, left, done). No retyping.
- Guests **do not need Aluta**. The treasurer can add pledges by hand too.

### 7.2 Payments
- Money entries do **not** flood the chat: a busy pot (Michango with 100 forwarded SMS) shows one **daily digest card** in the chat ("12 payments today · +1.85M"), while every entry lives in the Pochi tab.
- The same SMS forwarded by two committee members is caught by its reference and counted once.
- Guests pay as usual. The treasurer forwards each incoming SMS (share sheet → Aluta); Aluta matches the sender name/number to a pledge and updates it (🅿️ → ✅). Unclear names → one question to the treasurer.
- Event spending (venue, catering, décor) is recorded in the same pot: **collected · spent · remaining** always visible to the committee.

### 7.3 Sharing — two ways, both branded
**A. The WhatsApp message itself** (for people who won't click):
- One tap rebuilds the familiar list (🅰️ AHADI · 🅿️ AMEPUNGUZA · ✅ AMEMALIZA, numbered, with totals and payment channels).
- Ends with a short honest footer:
  `📒 Imeandaliwa kwa Aluta · Fuatilia: aluta.ozilane.com/m/<id>#<key>`
- The unlock code is **never put in the same message as the link** (that would add no protection). See 7.3 B for the two link modes.
- Optional **image card** (PNG) of the list with the Aluta mark, for groups that read images more than long texts.
- The treasurer presses send (share sheet / WhatsApp deep link). Aluta never posts or messages automatically.

**B. The public link** (live, read-only):
- `aluta.ozilane.com/m/<id>#<key>` opens a light web page (fast on low data, no app needed): event, progress ring, totals, the list with statuses, payment channels, last updated.
- **Privacy design:** the list is stored on the server **encrypted**; the key is in the part of the link after `#`, which browsers never send to servers. Even Aluta's server cannot read the list — the promise holds for people who are not on Aluta.
- **Two link modes, chosen by the treasurer:**
  - **Open (default):** anyone who has the link can read it — right for a list already shared in the event's WhatsApp group.
  - **Protected:** the page also asks for the treasurer's **namba ya siri**, shared separately (pinned message, voice, in person). Use when the link may travel beyond the group.
- **Who updates it:** every committee member with Aluta can publish a new version (each version numbered and signed); the page always shows the latest and "updated by <name> · <time>". No one device has to stay online.
- **Link preview** (WhatsApp card): Aluta logo + the event name only (the treasurer chooses whether to show the event name). Never names or amounts in the preview. (This also fixes the missing Open Graph tags noted earlier.)
- The page is not indexed by search engines; the treasurer can **revoke** the link at any time; it **expires** by default 30 days after the event.
- Bottom of the page, honest and non-pushy: *"Fuatilia live, kumbushwa ahadi yako na uandae michango yako — Aluta"* → download / join (with the treasurer as inviter: "Asha brought you here").

### 7.3b Contributors who are on Aluta
- Their payment echoes into My Pochi as **"Michango · <event>"** (social spending), matched with their own SMS so it isn't entered twice.
- Committee members who pay event costs from their own pocket are **Advances**, refunded from the pot like in a family pot.

### 7.3c Pledging from the link (v1.1)
- The public page may offer **"Weka ahadi"** (pledge): name + amount → arrives as a request the treasurer accepts. Growth with no extra work for the committee.

### 7.4 Reminders
- **"Remind the remaining"** prepares one polite personal message per pledger with what is left and how to pay; the treasurer sends each with a tap (WhatsApp/SMS). Never bulk, never automatic.
- Pledgers on Aluta get a gentle in-app reminder; they can tap "Nimelipa" to attach their SMS.

### 7.5 Privacy of the shared list
- Public list shows **names and amounts only** — no phone numbers of guests.
- Contributors on Aluta choose **"show my name" or "anonymous"**; for guests not on Aluta the treasurer can mark any line anonymous on request, and the public page has a small "ask the treasurer to hide my name" note.
- Publishing shows the treasurer a short notice: share only with the event group.

### 7.6 After the event
Final report: contributions, spending, balance and where it went (e.g. handed to the couple). Share/download as CSV or PDF; kept forever on the Together plan.

---

## 8. Self-reflection (My Pochi)
1. **Income sources** with types — Employment · Business ownership · Deals/short-term · Investments · Other. Each learns to recognise its money (payer name in SMS, number, wallet, category).
2. **Necessary costs (commitments)** with usual monthly amounts (family budget, rent, school fees, LUKU…) — combines Budgets + Regular payments. A commitment can point at a **pot** ("my monthly contribution to the Family pot"), so pot contributions count as necessary, not "other".
3. **Social commitments** — michango, harusi, misiba, send-offs: shown as their own group, neither necessary nor "other", because in Tanzania they are real obligations, not impulse spending.
4. **Other expenditures** = spending that matches no commitment and isn't social. Optional quick review: 👍 worth it · 👎 not worth it · 🤷 not sure.
5. **Not counted as spending at all:** advances (to be refunded), loans given, money held for a pot, transfers between own wallets.
6. **Sudden rise/fall:** each commitment **and each income source** vs its own usual level (average of last 3–6 months or the set amount); beyond ±20 % (adjustable) the app asks once why — quick reasons (prices went up · one-off event · extra people · emergency · bought in bulk · salary change · deal ended) + a note. Notes stay private in My Pochi and are kept with the month.
7. **Reflection report** for any period, plain words, Swahili/English: where money came from (with growth and over-dependence warnings), necessary costs vs plan with the user's notes, other expenditures with worth-it totals, savings rate and one encouragement + one habit to drop. Suggestions, never orders, never shaming.
8. **Download CSV** on every section.

Built first in Coin Diary (shared package), then moved into My Pochi.

---

## 9. Lasting data
- My Pochi and pots use Aluta's local storage, encrypted backup file (`LocalBackupService`), encrypted cloud backup (`e2ee_backup.py`, recovery key) and linked devices.
- **Add the money storage keys** to `LocalBackupService._isBackupKey` (and the cloud backup), or they would be left out.
- **Moving from Coin Diary:** My Pochi imports a Coin Diary backup file (wallets, entries, categories, budgets, debts, regular payments) in one step, so nothing typed so far is lost.
- **Pot history for late joiners:** the server purges delivered chats, so each member keeps the full pot record locally; new members / new devices receive history through a **sealed pot snapshot** (readable only by members) or a handover from another member's device.

---

## 9b. Bank statements in pots
The holder of a pot wallet (e.g. the company CRDB) can import its statement into the pot exactly as in My Pochi: read on the device, matched, charges grouped, nothing uploaded.

## 10. Plans
- **Free:** My Pochi complete; 1 Our Space pot + 1 group pot; recent pot history; Michango with link.
- **Together:** more pots, history forever, statements (PDF/CSV), approvals for partners, Vikoba, custom limits.
Upgrading means "never lose your records" — it never removes basic use.

---

## 11. ⚖️ Before public launch
1. Register Aluta/Ozilane with the **Personal Data Protection Commission (PDPC)** as a data controller/processor.
2. **Server location:** if servers are outside Tanzania, obtain the PDPC permit for transferring personal data abroad (sealed content helps; names, numbers and membership are still personal data).
3. **Breach plan:** short procedure for reporting personal-data breaches to the PDPC promptly.
4. **Consent screen** when joining a pot and when publishing a Michango link (Swahili + English).
5. Confirm with an advocate: record-book-only position under the NPS Act; status of in-app approvals as evidence.

---

## 12. Build order
1. **Shared package** — move Coin Diary's readers (SMS, receipts, quick entry, statements, categorising) and tests into a pure-Dart package; Coin Diary uses it unchanged.
2. **Self-reflection** in Coin Diary (§8) on real data.
3. **My Pochi in Aluta** on Aluta storage and backups (§9).
4. **Server:** sealed `money` message type (like `polls.py`), size limits, compat note.
5. **Pots v1:** templates, money card in chats, 💰 in the attach sheet, forward-to-pot, Pochi Yetu tab, echoes with confirmation, safe leaving.
6. **Michango v1** with WhatsApp import, sealed public link + unlock code, share text/image, reminders.
7. **Business approvals** (sole owner / partners), disputes, succession.
8. **Shared goals**, statements, Together-plan limits.
9. **v2:** Vikoba rounds, split a bill, voice entry.
10. Beta circle → compat checklist → public release with its own name and story.

---

## 13. Review log (rev. 2, 4 Dec 2026)
Fixed: business pots treat every submission as a request; partner proxy to avoid stalls; unlock code never shared with the link (Open vs Protected modes); any committee member can publish link updates; chat digest instead of one bubble per payment; duplicate SMS from two committee members counted once; anonymity for guests not on Aluta.
Added: echoes for Michango contributors and committee advances; pledge-from-link (v1.1); commitments that point at pots; "social commitments" group in reflection; income-source rise/fall notes; Coin Diary → My Pochi import; statement import into pot wallets.
