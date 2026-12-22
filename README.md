# Stint

A small time tracker for the Mac menu bar. Start it when you work, stop it when you don't, and
copy the hours into your timesheet at the end of the day, week or month.

<img src="docs/menu.png" width="300" alt="The Stint menu with the timer running"> <img src="docs/report.png" width="420" alt="The hours report for a week">

Everything stays on your Mac. There is no account, and Stint sends nothing anywhere unless you
connect it to a [server](#use-the-timer-from-other-devices).

## Install

You need a Mac with macOS 14 (Sonoma) or newer.

1. [Download **Stint.zip**](https://github.com/simon-iversen/stint/releases/latest/download/Stint.zip) and double-click it.
2. Drag **Stint** into your **Applications** folder, then open it from there.
3. The first time, macOS says it can't check the app, because it isn't from the App Store.
   Click **Done** (not *Move to Trash*), open **System Settings → Privacy & Security**, scroll
   down to the message about Stint and click **Open Anyway**. You only do this once.
   (On macOS 14 you can instead right-click the app and choose **Open**.)
4. Say yes to notifications if you want reminders.

A welcome window opens. Change the activities and categories to fit your job, then look for **⏱**
in the menu bar at the top of the screen. If it isn't there, the menu bar is full: quit another
menu bar app to make room.

To have Stint start with the Mac: ⏱ → ⚙ → **Launch at login**.

## Use

- **Start, Pause, Stop.** Pick an activity and a category first. Switch either one while the
  timer runs and Stint starts a new stretch for you.
- **Forgot something?** "Forgot to start? 5 10 15 min ago" fixes small slips. **adjust…** opens a
  window where you can change any time, remove a break or split a stretch in two.
- **Review & log…** shows one day, rounded to 15 minutes. Edit the rows, **Copy rows** into your
  timesheet, then **Mark as logged** so Stint stops reminding you. Rows you edit stay as you left
  them; **Reset from timer** goes back to the tracked time.
- **Hours report…** adds up a week, a month or any period. **Copy** it, or **Save as CSV** for
  Excel, Numbers or Google Sheets.
- **Pomodoro** and **Plan the day…** run work and break blocks, with a sound at each switch.

Stint also asks what to do with the time if you walk away with the timer running, and can remind
you to start it when you open a work app. Both are under ⚙ → **Settings → Reminders**.

## Your data

Your hours are in `~/Library/Application Support/Stint` (⚙ → **Show data folder**). Copy that
folder to back them up or move to a new Mac. Delete it, and the app, to remove Stint completely.

## Use the timer from other devices

Optional. Stint can follow a timer on a server, so you can also start and stop it from a web page
and it keeps running with the Mac closed: ⚙ → **Settings → Sync**, and paste the code the server
gives you. Your hours, activities and settings are then stored on that server too. Offline changes
are sent when you're back online. Pomodoro and day plans still run on the Mac.

There is no public server. To run your own, answer the requests in `Sources/Stint/Sync.swift`.

## Build it yourself

Needs Xcode. `./build.sh` makes `build/Stint.app` and `build/Stint.zip`; `swift test` runs the tests.
