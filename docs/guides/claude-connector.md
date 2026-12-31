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

Claude only reads, unless you are an admin and choose that it may make changes.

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
6. Read what the app will be able to do. If you are an admin, the page may also
   ask you to choose what it may do. See the next part.
7. Choose **Approve**.

**Connected apps** now lists Claude with **Figures and pages**, and says whether
it is **Read-only** or **Can make changes**.

If it says **Figures only**, Claude can read your numbers but not your pages.
Choose **Disconnect** there, then connect again from claude.ai.

## Choose whether Claude may make changes

Only an admin is asked this. For staff, Claude always only reads. Neither answer
is chosen for you:

- **Only read**: Claude cannot change anything in Registry.
- **Read and make changes**: Claude can set up programs, classes, sessions,
  locations and offers in your name, and publish offers. It cannot publish a
  program, take payments, make refunds, add people or accept terms.

If you are not sure, choose **Only read**. To change your answer later,
disconnect Claude as described below, then connect it again. Disconnect first: an
earlier connection keeps the answer it was given. The page **Connect an app**
tells you when one can still make changes.

If you stop being an admin, Claude can no longer make changes from that moment.
If you become one again, it can again, until you disconnect it.

## What Claude can see

- Your numbers: how many bookings, free places and children waiting there are
  for your programs, sessions and classes, and when they take place.
- Your money, if you may see it in Registry: what came in, what was paid back,
  what is still owed, and your prices.
- Your pages, if you may open them: the dashboard, **Program Setup**,
  **People**, **Payments** and your public page of programs. **People** shows
  the names and email addresses of the staff and admins listed there.

Claude can also tell you which tasks there are in Registry, such as adding a
location, and how far you are with those you started. See the next part.

What Claude reads becomes part of your conversation in claude.ai.

## Set something up in conversation

If Claude may make changes, you can ask it to do a task with you, such as "Set
up sessions for a new program" or "Add a location". It starts the task in your
name and goes through its steps, one at a time.

- Claude asks you what each step needs. Before it sends your answers, it should
  show them to you and wait for your yes. If it does not ask, tell it to.
- What you do not mention keeps the value it has, or takes Registry's default.
- When Registry refuses an answer, Claude tells you why, and you can answer
  again.
- An answer that was taken cannot be changed from the conversation. Often you can
  still change it yourself: Claude then gives you the link. Otherwise ask Claude
  to start the task again and leave the old one unfinished.
- Before a price is published, Claude should tell you the price, what is sold
  and the refund rule. A price that is published cannot be changed.

A class has nothing more to publish: families can book it as soon as its price is
published and it has dates.

Two things you must do yourself, in Registry:

- **Publish a program.** Claude sets it up and publishes its prices, but families
  see nothing of it until you publish the program: on your dashboard, under
  **Program Overview**, choose **All**, then **Publish** at that program. To take
  payments you must also have set up Stripe under **Payments**.
- **Finish a location.** Claude goes as far as its contact person. Nothing is
  saved until you press the button on that page.

Each start counts as one use of the task in your plan, as it does when you press
the button in Registry.

Some steps are closed to Claude: those that take money, give somebody access or
accept terms, and those that show families. Claude then tells you why and gives
you a link. Open it, signed in as yourself, fill in the page and press its
button. The earlier answers are kept in the task, but what that page does, such
as saving a location, is not done before that. When you are done, tell Claude,
and it goes on from there.

A page that is too long for Claude to see whole is left to you in the same way.

You can go on in the browser at any other step too: ask Claude for the link. Use
one of the two at a time. If you went on in the browser, Claude sees that its
answer comes too late, and looks again at where the task stands.

## Find it again

You can ask "What have I started and not finished?" at any time, also when
Claude only reads. Claude finds what was started in conversation and what you
began in Registry yourself, says at which step each one waits, and what that
step asks. It finds only your own. Nobody else's Claude finds yours.

If Claude got no answer when it started something, ask it to look for what you
have started before it tries again. Otherwise you may have it twice.

## See what an app did

In Registry, open your dashboard. Under **Settings**, choose **Connected apps**.
Below your connections, each app that did something as you has a list of its last
50 steps, the newest first: when, in which task, at which step, and whether the
task moved on, stayed at that step, or was refused. "Failed" means that something
went wrong in Registry. The answers themselves are not in the list. You see only
what was done as you, and nothing that you did in the browser. An app that you
disconnect keeps its list, which then says **Disconnected**.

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

The list of what the app did as you stays on that page.

Claude can read and change nothing more from that moment. What it has read stays in your
conversations until you delete them in claude.ai. You can remove the connector
there too.
