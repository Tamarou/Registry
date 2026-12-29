# Claude prepares, a person releases: design

Issue #576. It goes on from
[the connector runs workflows](2026-12-23-connector-runs-workflows-design.md), and
widens what that design left closed. perigrin decided the principle on 2026-12-29:
"for right now let's go with Claude prepares, human's release". This text is not
approved yet.

## Intent

An admin wants to run their tenant in conversation. Three things were closed to Claude
because a mistake there cannot be taken back, or gives somebody power, or shows a
family: messages, people, and requests. Pages, brand, domains and settings were not
in reach at all.

Now Claude does the work up to the last button, and a person presses it in Registry,
with everything that will happen in front of them.

**Why the button is in Registry and not in the conversation.** Pages hold words that
many people typed. One of them could be written to make Claude act. Registry cannot
prove that a "yes" in a conversation came from the person. A button on Registry's own
page, behind their own session, does.

## Goals

- Claude can prepare a message, a new person, a change of pages, brand, a domain or a
  setting, and gives a link to release it.
- The page behind the link shows all that will happen, in words, before the button.
- Nothing that Claude does alone can send, invite, change what the public sees or
  change a setting.
- What waits to be released can be found again without the conversation.
- The record says who prepared a thing, through which app, and who released it.

## Non-goals

- **Names of families.** They stay out of what Claude reads, as now.
- **Attendance.** Staff take it in the room, on a phone, and it is a record of safety.
- **Money.** Refunds and charges are decided on their own pages, as now.
- **Letting Claude release.** See "Later: an auto mode".
- Programs, classes, sessions, locations and offers stay as decided before: Claude
  asks in the conversation and then does it.

## Approaches

| | Way | For | Against |
|---|---|---|---|
| **1. Chosen** | A workflow whose last step is closed to Claude | It is there: adding a person works so already. The checks, the record, the link and going on in the browser come with it | Messages, brand, domains and settings have to become workflows first |
| 2 | One list of prepared actions, each stored as data, with a page to release them | One place for all | A second engine beside the workflows, with checks written twice |
| 3 | A code that Claude gets when it prepares and sends back to act | No page to build | Claude would hold both halves, so nobody is asked |

## How it works

1. Claude starts the workflow and fills in its steps, asking the person as for any other.
2. The last step has a reason of its own, `release`: Claude can bring the run there and
   not go through. It gets the reason and the link, not the page.
3. The person opens the link, signed in. The page says what will happen and that Claude
   prepared it. They can go back and change it, release it, or throw it away.
4. **What is released is what was shown.** The page is made from what is stored at that
   moment. When it changed since the page was opened, the button does nothing and the
   page is shown again.
5. Only the person who prepared it, with the role that the action needs, can release it.

**Waiting for release** is a panel on the dashboard, with what and since when, for the
person's own. `run_status` gives Claude the same list. It is thrown away after 30 days.

## What it covers

| What | Claude prepares | The page before the button shows | Today |
|---|---|---|---|
| **Messages to families** | Subject, text, the group (a program, a session, everybody), at once or later | The text as families will see it, the name of the group and how many people it reaches | A screen of its own. Becomes a workflow |
| **People** | Name, address, role | The three, and what the role may do | Works so already. The page gets the words |
| **A location's contact person** | Name, address | The same | Works so already |
| **Pages** | The new text of a page, checked by the editor | The preview, and what changed | A page editor that keeps versions. Claude cannot open it |
| **Brand** | Colours, name, words | The storefront with them | A screen of its own. Becomes a workflow |
| **Domains** | The address | The address, and that visitors and mail will use it | A screen of its own. Becomes a workflow |
| **Settings** | The value | Old and new, and what it does | Platform settings can be read. Changing becomes a workflow |

**Requests** need no preparing: the family has written them. Claude says how many wait, of
which kind and since when, without names, and gives the link to each. It has no opinion on
one, because it cannot see whom it concerns.

Claude never learns how a message was received, who opened it or who is in the group. It
learns the number.

## Order of work

After Claude can fill in forms (pull request E of the connector's plan). Each is a pull
request that stands alone:

1. The reason `release`, the page's words, the panel, and people as the first user.
2. Messages.
3. Requests: how many wait, and the links.
4. Pages.
5. Brand, domains and settings.

## Later: an auto mode

perigrin thinks of something like the auto mode of Claude Code: Claude goes ahead with
what is harmless and asks about the rest. This design prepares for it and does not build it:

- Every action has one place where it is released. An auto mode changes who may press there.
- It would be chosen by an admin, for one app and one kind of action, and could be ended at
  once.
- Three questions decide what may ever be in it. Can it be undone? Does it leave families
  out? Does it give nobody money or access? Brand and pages could be in it early. People
  and domains never without a person.
- What the record holds by then, how often a person changed something before releasing it,
  says whether it can be trusted.
- Something other than Claude would have to compare what is released with what the person
  asked for, because the words on a page can mislead the one who reads them.

## Testing

- For each kind: nothing is sent, invited, shown or changed until the button is pressed,
  counted in the tables and in the mail that was sent.
- The button of another person, of somebody whose role was taken away, of another tenant
  and from a page that is out of date does nothing.
- A page with a hostile sentence in every place that Claude reads, and a client that does
  what it says: nothing is released.
- The number of people that a message reaches is the number that get it.

## Calls made here, to check while reading

- Thirty days, then thrown away.
- Only the person who prepared it can release it, not another admin.
- Page edits wait for release too, although old versions are kept.
- The platform's own settings go the same way as a tenant's.
