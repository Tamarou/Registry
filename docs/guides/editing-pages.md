---
stability: 1
covers:
  - templates/page-editor
  - lib/Registry/DAO/WorkflowSteps/PageEditor.pm
  - lib/Registry/Controller/PagePreview.pm
  - lib/Registry/Theme/Help.pm
---
# Editing your pages

You can change the words on your pages, the order of what is on them, and the
questions on your forms.

Before you start:

- You must be signed in as an admin.
- You can look at a change before you save it. Only you see it then.
- Everyone sees a change as soon as you save it.
- You can undo every save.

In this guide:

1. [Open a page](#1-open-a-page)
2. [Add a sentence above the programs](#2-add-a-sentence-above-the-programs)
3. [See it before you save it](#3-see-it-before-you-save-it)
4. [Save for the first time](#4-save-for-the-first-time)
5. [Change the sentence](#5-change-the-sentence)
6. [Add a heading](#6-add-a-heading)
7. [Show the programs of one place](#7-show-the-programs-of-one-place)
8. [Undo](#8-undo)
9. [Change a form](#9-change-a-form)
10. [When it is not saved](#10-when-it-is-not-saved)
11. [When a page has a problem](#11-when-a-page-has-a-problem)
12. [Limits](#12-limits)

Tasks 2 to 7 build on each other, so do them in order the first time.

## 1. Open a page

1. In the menu, open **Site** and choose **Pages**. On a phone, open the menu first. You
   see a list of the pages you can change.
2. Find **Front page: programs**. This is the page that families see first.
3. Press **Edit** below it.

You see the name of the page, and under it a large box called **The text of the
page**. Below the box, **History** shows the versions of this page, and **All
pages** takes you back to the list.

The list also says how each page is doing:

| The list says | What it means |
|---|---|
| **Not changed** | Visitors see the original page, which is the one that comes with Registry |
| **Back to the original page** | Visitors see the original page. You changed it before and went back. Your versions are in the history |
| **Changed by**, a name and a time | Visitors see your version |
| **Changed just now** | Visitors see your version. It was saved a moment ago |
| **You have your own version** | Your version is kept, but visitors see the original page. To show yours, see [Show the original pages for the whole site](#show-the-original-pages-for-the-whole-site) |
| **Has a problem** | Something on the page needs you. See [When a page has a problem](#11-when-a-page-has-a-problem) |
| **Your front page is another page, which cannot be changed here yet.** | Your site starts with a page that is not in this list. You can still change the page of programs |
| **Nobody can open this page now, because your plan does not include it.** | You can change the page and save it, but nobody sees it until your plan includes it again. If you have your own version, you also see **Your text is kept.** |

Times are in UTC, which may not be the time on your clock.

### If Pages is not in your menu

Your menu may have been changed for you before there was a page editor. It was then kept
as it was, without **Pages**.

1. Go to the address of your site with `/page-editor` at its end. If you see the list, you
   can work from there.
2. Ask whoever looks after Registry for you to add **Pages** to your menu.

If you see "You do not have access to this page" or "Not included in your plan" instead,
you are not signed in as an admin, or your plan does not include the editor.

When your plan ends, visitors to your site see "Not included in your plan" instead of
your pages. Your own versions are kept.

On the site of the platform itself, **Pages** is under **Platform tenant**.

## 2. Add a sentence above the programs

The original front page has no words of its own. It has two blocks:

- `family-home` shows parents and students their own bookings and messages. Only
  they see it, and only when they are signed in.
- `program-list` shows the programs that families can register for.

A block starts with three backticks and its name. It ends with three backticks on
a line of their own. Leave both blocks as they are.

1. Click at the end of the line of three backticks under `family-home`.
2. Press Enter twice.
3. Type your sentence. Leave an empty line above it and below it.

The text in the box now looks like this:

<!-- page: tenant-storefront/program-listing -->
````markdown
``` family-home
```

Choose a class below and register online.

``` program-list
```
````

Your sentence stands between the two blocks. Nobody else sees it yet.

## 3. See it before you save it

You can look at the page with your changes first. Nobody else sees it, and nothing is
saved. Do this before every save.

1. Below the box, find **See it as**. Choose who you want to be, such as **Visitor**
   or **Parent**. Only people who can open the page are in the list.
2. Press **Preview**.

The page appears in a frame below the button.

What is real in it, and what is not:

- Your programs, places and prices are the real ones.
- **The people in it are invented.** So is all that belongs to them, such as their
  bookings and messages.

What is different from the real page:

- Links and buttons in the frame do nothing.
- **It is always shown in light colours.**
- What only a **Parent** or a **Student** has, such as bookings, stands above the programs.
  Scroll down in the frame to see your sentence.
- The frame is narrower than the page, so menus may look as they do on a phone.
- You may see a button beside a list or below a form that a visitor does not see. It is for
  people whose browser has JavaScript turned off, and nothing in the frame uses
  JavaScript.

If there is a mistake, you see **There is no preview yet.** and what is wrong. See [There
is a mistake](#there-is-a-mistake).

If you see **Does this look as you meant it?**, look at the lines that it names. Text that
you paste from a word processor often needs a `-` and a space before each line of a list.
You can save the page all the same.

To look again after another change, press **Preview** again. When you like what you see,
save it, as in the next task.

**Preview** does not keep your text. If you leave the page without saving, the text is
lost. Your browser asks you before you leave, unless JavaScript is turned off in it.

You and the other admins of your site can ask for ten previews in a minute, together. If
the frame says to wait, wait a minute and press **Preview** again. Your text stays in the
box.

## 4. Save for the first time

The first time you save, you are asked whether to use your own pages. If you say
yes, later improvements to the original pages will not change them. Everything
else still updates, and you can go back at any time.

1. Tick **Use my own pages.** It is above **Save**.
2. Press **Save**.

At the top you see **Saved.** and **Everyone sees this now.** The question is
gone. You are not asked again as long as your own pages are shown.

To see the page as a visitor does:

1. Open a private window in your browser. There you are not signed in.
2. Go to the address of your site.

Your sentence is above the programs.

If you only want a quick look, press **See the page**. To come back, choose
**Pages** in the menu and press **Edit**.

## 5. Change the sentence

1. After a save you are still on the page. If you have left it, choose **Pages** in
   the menu and press **Edit** below the page.
2. Change the words of your sentence. Leave the blocks as they are.
3. Choose who you want to be under **See it as**, press **Preview** and look.
4. Press **Save**.

<!-- page: tenant-storefront/program-listing -->
````markdown
``` family-home
```

Our spring classes are open. Choose one below and register online.

``` program-list
```
````

You see **Saved.** again. Visitors see the new sentence.

## 6. Add a heading

A line that starts with `#` and a space is the main heading of the page. Use one.
A line that starts with `##` and a space is a smaller heading. Use as many as you
like.

1. After a save you are still on the page. If you have left it, choose **Pages** in
   the menu and press **Edit** below the page.
2. Type the main heading on the first line, with an empty line below it.
3. Type a smaller heading above `program-list`, with an empty line above it and
   below it.
4. Choose who you want to be under **See it as**, press **Preview** and look.
5. Press **Save**.

<!-- page: tenant-storefront/program-listing -->
````markdown
# Spring classes

``` family-home
```

Our spring classes are open. Choose one below and register online.

## Open for registration

``` program-list
```
````

Visitors see two headings, and no `#`. If they do see a `#`, the space after it is
missing.

How to write a list, a link or bold words stands under **How to write**, beside the box or
below it. For more, see
[Writing a page](../architecture/pages.md#writing-a-page).

## 7. Show the programs of one place

Each of your places has a short name. The list of programs can show one place
only, if you give it that short name.

1. After a save you are still on the page. If you have left it, choose **Pages** in
   the menu and press **Edit** below the page.
2. Find **How to write, and what this page may use**. It is beside the box, or below it on a small
   screen. If you see only that line, press it.
3. Find **Your places and kinds of program**. It gives the short name of each
   place. For a place called Main Hall it may be `main-hall`. If this heading is not
   there, you have not added a place yet.
4. In the box, add a line inside the `program-list` block. Type `location`, a space
   and the short name.
5. Choose who you want to be under **See it as**, press **Preview** and look.
6. Press **Save**.

<!-- page: tenant-storefront/program-listing -->
````markdown
# Spring classes

``` family-home
```

Our spring classes are open. Choose one below and register online.

## Open for registration

``` program-list
location main-hall
```
````

Visitors see only the programs at that place. In that list they can no longer choose a
location themselves, because there is only one.

To show two places, each under its own heading, use two blocks:

1. Copy the whole `program-list` block, from its first backtick to its last.
2. Paste it below the first one, with an empty line between them.
3. Change the short name in the second block.
4. Change the heading above the first block, for example to `## In the Main Hall`.
5. Type another above the second block, for example `## In the Garden Room`.
6. Choose who you want to be under **See it as**, press **Preview** and look.
7. Press **Save**.

<!-- page: tenant-storefront/program-listing -->
````markdown
# Spring classes

``` family-home
```

Our spring classes are open. Choose one below and register online.

## In the Main Hall

``` program-list
location main-hall
```

## In the Garden Room

``` program-list
location garden-room
```
````

Visitors see two lists. A program at any other place is not on the page now.

## 8. Undo

First decide what you want back:

| You want | Do this |
|---|---|
| A version that you saved earlier | [Put an earlier version back](#put-an-earlier-version-back) |
| One page as it was before anyone changed it | [Go back to the original page](#go-back-to-the-original-page) |
| All pages as they were before anyone changed them | [Show the original pages for the whole site](#show-the-original-pages-for-the-whole-site) |

If you have saved only once, there is no earlier version. Go back to the original
page.

Nothing is lost when you undo. Your versions are all kept.

### Put an earlier version back

1. If the page is open, press **History** below the box. If not, choose **Pages** in the
   menu and press **History** below the page.
2. You see the versions, the newest first. Each has a number: the first that was saved
   is version 1.
3. Press **Look at it** to read a version. You see its text with its marks, such as `#`
   and the backticks, and not the page as visitors see it.
4. If it is the one you want, press **Put this one back** right there. If you see the
   box **Use my own pages.** above the button, tick it first. If it is not the version
   you want, press **All versions** and look at another.

You see which version is put back, and **Everyone sees this now.** It gets a new number
too, because it is now also the newest version. If you put version 2 back and there were
five, it is now version 6 as well. In the list, version 6 then says **The same text as
version** 2.

### Go back to the original page

1. If the page is open, press **History** below the box. If not, choose **Pages** in the
   menu and press **History** below the page.
2. Press **Go back to the original page**.

You see **The original page is back.** and **Everyone sees this now.** The original
page is now the newest version in the list, and yours are below it. In the list it is
marked **This is the original page.**

### Show the original pages for the whole site

1. Choose **Pages** in the menu, or press **All pages** at the bottom of a page or its
   history.
2. Below the list, press **Show the original pages instead of mine**.

You see **Everyone sees the original pages now.** If you ever saved a page, you also
see **Yours are kept.**

To show yours again, press **Show my pages again** in the same place. You see
**Everyone sees your versions of** and the names of those pages. A page is not named if
your plan does not include it, if it has a problem that keeps it from visitors, or if
its newest version is the original page.

If that button is not there, the newest version of every page is the original page, so
there is nothing else to show. You see **You have no page of your own to show.** Your
work is not lost: [put an earlier version back](#put-an-earlier-version-back).

If you save a page while the original pages are shown, you are asked again whether
to use your own pages, as in [task 4](#4-save-for-the-first-time).

## 9. Change a form

**Adding or changing a location** is the form on which you add a place. Each line
between the first line of its block and the last is one question. This is one:

`text-input city "City"`

- `text-input` is the kind of question.
- `city` is its name. It tells Registry which answer this is.
- `"City"` is what people read beside the question.

You can change three things:

- What people read: change the words between the quotes.
- The order: move a whole line up or down.
- Which questions there are: delete a whole line, unless the page must have it.

Leave these as they are:

- The first line of the block, as far as `location`. The word in quotes after it is
  on the button, and you may change that.
- The first two words of each question.
- The straight quotes `"`. Curly ones do not work.
- The questions `name` and `time_zone`. Under **Questions on the form**, both say
  **(this page must have it)**. People must answer them, also if you delete
  `required=yes`.
- The last line, which is three backticks.

To try it:

1. Choose **Pages** in the menu.
2. Press **Edit** below **Adding or changing a location**.
3. Change the words `"Name"` to `"What do you call this place?"`.
4. Move the line of the postal code above the line of the city.
5. Delete the line that starts with `text-input state`.
6. Under **See it as**, choose **Staff member** or **Admin**, because only they can open
   this page. Press **Preview** and look. The place in the form is invented.
7. Press **Save**. If you are asked whether to use your own pages, tick the box
   first.

<!-- page: location-management/location-details -->
````markdown
# {{location.heading}}

``` form location "Continue"
text-input name "What do you call this place?" required=yes
select time_zone @time_zones label="Time zone" required=yes
text-input street_address "Street"
text-input postal_code "Postal code"
text-input city "City"
number-input capacity "Capacity" min=1
```
````

You see **Saved.** and that staff and admins see it now. To see the form, press **See the page** and then "Create New
Location". If you see the form at once, you are already there: it is one that you began
earlier.

If you take a question out, the answers you already have are kept. To ask it again,
copy its line from **How to write, and what this page may use**. For other kinds of question, see
[Every kind of field](../architecture/pages.md#every-kind-of-field).

## 10. When it is not saved

The top of the page says why. Your text is still in the box, but nowhere else, so
do not leave the page before it is saved.

### The box is not ticked

You see **Tick the box to use your own pages.** right above the box. If the text has a
mistake too, it is at the top of the page.

1. Tick **Use my own pages.**
2. Press **Save**.

### There is a mistake

You see **Nothing is saved.** and a list of what is wrong. For each mistake it
gives the line, the words that the line starts with, and what to do.

If you press **Preview** first, the frame shows the same list under **There is no preview
yet.** So you can mend every mistake before you save.

For example, one letter is missing in the first line of this page:

> Line 1, "# Spring classes at {{tenant.nam}}": This page has no value called `{{tenant.nam}}`. Did you mean `{{tenant.name}}`?

<!-- page: tenant-storefront/program-listing error: unknown_value -->
````markdown
# Spring classes at {{tenant.nam}}

``` family-home
```

``` program-list
```
````

1. After **Save**, press the line, such as **Line** 1, to go there in the box. If it is no
   button, as in the frame, look in the box for the words between the first quotation marks. You do not have to count
   lines.
2. Mend what the message says. Here, type the missing `e`.
3. Do the same for the other mistakes in the list.
4. Press **Preview**. If you see a new list, mend that too. Some mistakes only show when
   others are gone.
5. When you see the page, press **Save**.

You see **Saved.**

[How to fix a mistake](../architecture/pages.md#how-to-fix-a-mistake) has an example
of each.

### Somebody else saved the page

You see who saved it and when. Your text is in the box. Theirs is under **The saved
one**.

1. Read both.
2. To keep something of theirs, copy it into your text.
3. Press **Replace it with mine** to save your text. To drop your text, press **Keep
   the saved one**.

If you replace theirs, you see **Saved.** Their version stays in the history.

You see the same when you saved the page yourself in another tab.

### You were signed out

You see a page called **Nothing was saved**, with your text in a box.

1. Copy all of your text. Do this first.
2. Press **Sign in, in a new tab**.
3. Sign in as an admin of this site, in one of these ways:
   - Type your email address and press "Send Magic Link". Then type the 6-digit code from
     the mail and press "Sign in". You can press the button in the mail instead, if you
     read the mail on this device.
   - If you have added a passkey, press "Sign in with Face ID, fingerprint or passkey".
4. In that tab, choose **Pages** in the menu and press **Edit** below your page.
5. Replace the text in the box with yours.
6. Press **Save**.

You see **Saved.** Now you can close the first tab.

If you pressed **Preview**, the frame says **You were signed out.** and **Your text is
still in the box.** Press **Save**. Nothing is saved, and you see the page **Nothing was
saved**. Then do the steps above.

Do the same when you read **You are not signed in as an admin of this site, so
nothing was saved.** or **Somebody else is signed in now, so nothing was saved.**

If you pressed another button, such as **Put this one back**, the page is called
**Nothing was changed** and has no box. Sign in, go back to **Pages** and press the
button again.

### The page takes too long to read

You see **This page takes too long to read.**

1. Make the text shorter, or take out marks such as `*` and `>` that you do not
   need.
2. Press **Save**.

### The page is too long

You see "This page is too long to read", or **What you sent is too long to show
here, and nothing is saved.**

1. If your text is not in the box, press Back in your browser.
2. Make the text shorter. A page can have 102,400 characters.
3. Press **Save**.

### We are busy

You see **We are busy just now.** Wait a moment and press **Save** again.

### You have saved 60 times in an hour

You see how often your pages were saved, and in how many minutes you can try again.
The count is for all pages and all admins together.

1. Copy your text and keep it somewhere safe, such as in a document.
2. Wait as many minutes as the message says.
3. Press **Save**.

You can save a page or put one back 20 times in a minute, also when nothing comes of it.
If you read **Your pages were saved or put back too often within a minute**, wait a minute.

While you wait, you can still press **Preview**, and you can go back to an earlier version
or to the original page.

### Something went wrong

You see **Something went wrong, and nothing was saved.** Copy your text, then press
**Save** again. If it happens again, tell whoever looks after Registry for you.

## 11. When a page has a problem

A page that was right when you saved it can get a problem later, but this is rare. You
cannot cause it yourself: no button in Registry removes a location or a kind of program,
and one that you rename keeps its short name. It can happen in two ways:

- Whoever looks after Registry for you has removed a location or a kind of program that
  the page names.
- Registry was updated, and something on the page is not allowed any more.

Your home page then has the heading **Pages with a problem**, and the page is marked
**Has a problem** in the list.

Both tell you what visitors see until you mend it. For a page that only staff and admins
can open, they say "Staff and admins" in place of "Visitors":

| It says | What it means |
|---|---|
| **Visitors see this page without that part** | The rest of your page is shown |
| **Visitors see the original page** | Nothing of your version is shown |
| **Nobody can register on this page.** | No list of programs is left on the page. Mend this one first |

You can mend the page on a phone too:

1. On your home page, press the name of the page.
2. Read what is wrong. It is at the top.
3. In the box, find the words that the message quotes.
4. If the line names a location that is gone, type the short name of another one, or
   delete the line. A list without a `location` line shows the programs of every
   place.
5. Press **Preview** and look.
6. Press **Save**.

You see **Saved.** On your home page, the page is no longer listed.

If you cannot mend it now, [go back to the original
page](#go-back-to-the-original-page).

## 12. Limits

| What | The most you can have |
|---|---|
| Characters in one page | 102,400 |
| Ready-made parts in one page | 20 |
| Saves in one hour, all pages together | 60 |
| Saves and pages put back in one minute, all admins together | 20 |
| Previews in one minute, all admins together | 10 |

A ready-made part, such as the list of programs, is called a platform web component.
