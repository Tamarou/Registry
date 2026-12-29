---
stability: 1
covers:
  - lib/Registry/MCP
  - lib/Registry/Controller/Connector.pm
  - lib/Registry/Controller/OAuth.pm
  - templates/oauth
---
# Asking Claude about your programs

You can connect Claude to Registry and ask it about your programs, your
bookings and what is on your pages.

Claude can only read. It cannot change anything in Registry.

Before you start:

- You need an account at claude.ai that lets you add a custom connector.
- You must be an admin or a member of the staff. Parents cannot connect Claude.
- Each person connects for themselves. Claude then sees what that person may
  see, and no more.

## Connect Claude

1. Sign in to Registry and open your dashboard.
2. Scroll down to **Settings**, near the end of the dashboard, and choose
   **Connected apps**.
3. Copy the address that ends with `/mcp`.
4. In claude.ai, open the settings for connectors and add a custom connector.
   Paste the address there, and choose to connect.
5. Registry opens a page called **Connect an app**. Sign in first if it asks
   you to. Check that the page names your organization and you. It also says
   that the app's name is **unverified**. That is normal: Registry only knows
   the name that the app gave itself, and any app can call itself Claude. Go on
   only if you have just started this yourself in claude.ai, and the page says
   **Your answer is sent to claude.ai**. If another address stands there, choose
   **Deny**.
6. Read what the app will be able to do, and choose **Approve**.

**Connected apps** now lists Claude with **Figures and pages**.

If it says **Figures only**, Claude can read your numbers but not your pages.
Choose **Disconnect** there, then connect again from claude.ai.

## What Claude can see

- Your numbers: how many bookings, free places and children waiting there are
  for your programs, sessions and classes, and when they take place.
- Your money, if you may see it in Registry: what came in, what was paid back,
  what is still owed, and your prices.
- Your pages, if you may open them: the dashboard, **Program Setup**,
  **People**, **Payments** and your public page of programs. **People** shows
  the names and email addresses of the staff and admins listed there.

Claude can also tell you which tasks there are in Registry, such as adding a
location. You carry them out in Registry yourself.

What Claude reads becomes part of your conversation in claude.ai.

## What Claude does not see

Registry leaves out the details of children, of their families and of whoever
paid. Where a page shows them to you, Claude gets only the words "hidden: a
person's details".

Some pages are closed to Claude altogether, such as those for bookings, refunds
and requests. Claude then tells you why, and gives you a link to open the page
yourself.

Registry cannot tell when somebody has typed a name into the description of a
program. Claude reads such a text as it is, so keep children's names out of it.

## Three things to ask

- "What is on my dashboard today?"
- "Which sessions still have free places?"
- "What is left to do in Program Setup?"

Claude can be wrong about what it read. Check in Registry before you act on a
number.

## Disconnect Claude

1. In Registry, open your dashboard. Under **Settings**, choose **Connected
   apps**.
2. Choose **Disconnect** beside the app. If Claude is listed more than once,
   disconnect each.

Claude can read nothing more from that moment. What it has read stays in your
conversations until you delete them in claude.ai. You can remove the connector
there too.
