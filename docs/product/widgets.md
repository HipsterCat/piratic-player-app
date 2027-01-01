# Widgets

iPhone, iPad and Mac, small, medium and large (Sasha, 2027-01-01).

- **Continue Watching**: the cards of Home's row, in its order, with the same words and covers.
  A press does what the card's press does: the title plays, or its page opens.
- **New Episodes**: the followed series with episodes out and not watched, in the order of
  «Подписки», the newest episode first. A press opens the series' page.

The app writes what the widgets show (`WidgetPublisher` → `WidgetFeed`, the App Group); the
extension reads it and downloads the covers. It has no account and never asks Кинопаб, so a
widget is as fresh as the app's last look: in use, or its background look a few times a day.
A series the calendar counts (followed on the device) also carries its coming days, so its
new episode appears on time without the app. Signing out empties both.

A Mac test copy (`-PIRATICBackgroundCopy YES`) writes nothing. To look at the widgets without an
account: a Debug build on a simulator with `-PIRATICWidgetFixture YES`.
