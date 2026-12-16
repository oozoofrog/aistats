-- Keep the older osascript entry point for the new panel and compact HUD.
on run argv
    set here to POSIX path of (path to me)
    set folder to do shell script "/usr/bin/dirname " & quoted form of here
    return do shell script "/usr/bin/swift " & quoted form of (folder & "/check-popover.swift") & " " & quoted form of (item 1 of argv)
end run
