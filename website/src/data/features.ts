/* Every optional feature, grouped by what it's for. `id` is the
   feature's own name in the app and its picture in assets/features. Left out:
   Extra Brightness, which the app doesn't have yet, and Notifications, which
   newer versions of macOS don't allow. */

export type Feature = { id: string; name: string; line: string; radius?: number };

export const GROUPS: { title: string; features: Feature[] }[] = [
  {
    title: 'Everyday',
    features: [
      { id: 'timers', name: 'Timers', line: 'Countdowns, focus rounds and a stopwatch on a dial you turn, with the time left in the closed notch.' },
      { id: 'keepAwake', name: 'Keep Awake', line: 'For an hour, until a time, or while an agent works. Even with the lid closed.' },
      { id: 'quickToggles', name: 'Quick Toggles', line: 'Dark mode, desktop icons, eject disks, empty the Trash, lock and more.' },
      { id: 'quitApps', name: 'Quit Apps', line: 'See every open app and quit them one by one, or all at once.' },
      { id: 'cleaningMode', name: 'Cleaning Mode', line: 'Lock the keyboard while you wipe it down.' },
      { id: 'commandBar', name: 'Command Bar', line: 'Find apps, windows and files, do the math, or run a script from one field.' },
      { id: 'radialMenu', name: 'Radial Menu', line: 'A wheel of your apps, files and tools, right around the pointer.', radius: 999 },
      { id: 'quickPanel', name: 'Quick Panel', line: 'A floating palette of your favorite apps, files and links.' },
    ],
  },
  {
    title: 'Clipboard and files',
    features: [
      { id: 'notes', name: 'Notes', line: 'Jot things down, and set reminders that alert you on time.' },
      { id: 'clipboardHistory', name: 'Clipboard History', line: 'Search, pin and paste what you’ve copied. It stays on your Mac.' },
      { id: 'clipboardAutoClear', name: 'Clear Clipboard', line: 'Empty the clipboard after a delay, or when your Mac sleeps or locks.' },
      { id: 'plainPaste', name: 'Paste as Plain Text', line: 'Paste without the formatting. What you copied stays as it was.' },
      { id: 'cleanURL', name: 'Clean Links', line: 'Strip the tracking from links as you copy them.' },
      { id: 'fileShelf', name: 'File Shelf', line: 'Drop files, text and links on the notch, then drag them out later.' },
      { id: 'downloads', name: 'Downloads', line: 'Follow downloads on their way in and open them when they finish.' },
      { id: 'snippets', name: 'Text Snippets', line: 'Type a short trigger, get the full text.' },
      { id: 'finderShortcuts', name: 'Finder Shortcuts', line: 'Cut and paste files, rename with F2, and paste a picture as a file.' },
    ],
  },
  {
    title: 'Agents',
    features: [
      { id: 'agentUsage', name: 'Usage and Limits', line: 'Force click the numbers in the notch for your plan’s limits, tokens and API value.' },
    ],
  },
  {
    title: 'Music and sound',
    features: [
      { id: 'volumeMixer', name: 'Volume Mixer', line: 'A volume and an output for every app, past 100% if you like.' },
      { id: 'outputSwitcher', name: 'Output Switcher', line: 'Change speakers with a shortcut, and turn down when headphones leave.' },
      { id: 'micTools', name: 'Microphone', line: 'Pick the mic you prefer, set its level, and mute every one at once.' },
      { id: 'musicBlocker', name: 'Music App Blocker', line: 'Stop Music from opening when you press Play.' },
      { id: 'lyrics', name: 'Lyrics', line: 'The words in time with the song, looked up on LRCLIB.' },
      { id: 'equalizer', name: 'Live Equalizer', line: 'Bars that move with what’s playing.' },
    ],
  },
  {
    title: 'Windows and Dock',
    features: [
      { id: 'windowLayout', name: 'Window Layout', line: 'Snap windows into halves, thirds or fourths with a drag or a shortcut. Copies your setup from Rectangle.' },
      { id: 'appSwitcher', name: 'App Switcher', line: 'Switch between windows, not only apps, with previews and search. It goes to the desktop they’re on.' },
      { id: 'dockPreview', name: 'Dock Preview', line: 'Hover a Dock icon to see its windows and pick one.' },
      { id: 'dockClicks', name: 'Dock Clicks', line: 'Click the front app’s icon to minimize it, hide it, or go through its windows.' },
      { id: 'maximizeWindows', name: 'Maximize Windows', line: 'The green button fills the screen without making a new Space.' },
      { id: 'spacesOrder', name: 'Fixed Space Order', line: 'Your Spaces stay in the order you put them.' },
      { id: 'quitOnClose', name: 'Quit on Close', line: 'The apps you choose quit when their last window closes.' },
      { id: 'quitProtection', name: 'Quit Protection', line: 'Hold ⌘Q or press it twice, so a slip doesn’t quit.' },
      { id: 'focusFollowsMouse', name: 'Focus Follows Mouse', line: 'Point at a window and it comes forward.' },
    ],
  },
  {
    title: 'Mouse and keyboard',
    features: [
      { id: 'smoothScroll', name: 'Smooth Scrolling', line: 'A fluid glide for your mouse wheel.' },
      { id: 'linearScroll', name: 'Linear Scrolling', line: 'Every notch of the wheel scrolls the same number of lines.' },
      { id: 'scrollDirection', name: 'Scroll Direction', line: 'Reverse the mouse wheel and leave the trackpad alone.' },
      { id: 'sidewaysScroll', name: 'Sideways Scrolling', line: 'Hold a key to scroll sideways with the wheel.' },
      { id: 'pointerAcceleration', name: 'Pointer Acceleration', line: 'Turn it off, and get your own setting back when you’re done.' },
      { id: 'sideButtons', name: 'Side Buttons', line: 'Back and Forward on your mouse, in Finder, browsers and more.' },
      { id: 'mouseButtons', name: 'Mouse Button Shortcuts', line: 'Give extra buttons a shortcut or a drag gesture.' },
      { id: 'middleClick', name: 'Middle Click', line: 'Press the trackpad with three fingers.' },
      { id: 'clickFilter', name: 'Extra Click Filter', line: 'Ignore the double clicks a worn mouse makes.' },
      { id: 'keyDebounce', name: 'Key Debounce', line: 'Ignore the double letters a worn keyboard types.' },
      { id: 'superKey', name: 'Super Key', line: 'Turn Caps Lock into a shortcut key, with its own tap action.' },
    ],
  },
  {
    title: 'Capture and media',
    features: [
      { id: 'screenshot', name: 'Screenshot', line: 'Capture an area, a window or the screen, to a folder or just the clipboard. Mark it up and blur what’s private.' },
      { id: 'screenRecording', name: 'Screen Recording', line: 'Record with sound and your voice, then trim it and save a video or a GIF.', radius: 999 },
      { id: 'textRecognition', name: 'Copy Text from Screen', line: 'Read text or a QR code from any part of the screen, offline.' },
      { id: 'colorPicker', name: 'Color Picker', line: 'Copy any color on screen as HEX, RGB, HSL or SwiftUI.' },
      { id: 'mediaTools', name: 'Media Tools', line: 'Convert images, shrink video, add a watermark, make a GIF.' },
    ],
  },
  {
    title: 'Apps and cleanup',
    features: [
      { id: 'appUpdates', name: 'App Updates', line: 'Check your apps for updates, all in one list.' },
      { id: 'cleaner', name: 'Cleaner', line: 'Look through caches, logs and leftovers, then move them to the Trash.' },
      { id: 'uninstaller', name: 'Uninstaller', line: 'Remove an app along with the files it left behind.' },
      { id: 'homebrew', name: 'Homebrew', line: 'Search, install and remove packages without a terminal.' },
      { id: 'portManager', name: 'Ports', line: 'See what’s listening on a port, and stop it.' },
      { id: 'diskImageInstaller', name: 'Disk Image Installer', line: 'Install the app from a disk image and eject it.' },
      { id: 'messagingDownloads', name: 'Messaging Downloads', line: 'Go through the files chat apps saved, and clear them out.' },
    ],
  },
  {
    title: 'System and displays',
    features: [
      { id: 'displays', name: 'Displays', line: 'Brightness and volume for your monitors, with a dial that grows out of the notch as you press the keys. Click or drag it to go on by hand.' },
      { id: 'bluetoothSleep', name: 'Bluetooth on Sleep', line: 'Bluetooth goes off while your Mac sleeps and back on when it wakes.' },
      { id: 'systemAlerts', name: 'System Alerts', line: 'Your charger\'s wattage as you plug in, and a word about high CPU, heat, or a disk or battery running low.' },
      { id: 'menuBarReadouts', name: 'Menu Bar Readouts', line: 'Put the readings you choose in the menu bar.' },
    ],
  },
];

export const FEATURES = GROUPS.flatMap((g) => g.features);
