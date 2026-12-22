/* What the story leaves out: the features that open away from the notch, and
   the rest in plain words, grouped the way Settings groups them. */

const GROUPS: { title: string; line: string }[] = [
  { title: 'Everyday', line: 'Countdowns and focus rounds, a Mac that stays awake while an agent works, quick toggles, and a cleaning mode that locks the keyboard.' },
  { title: 'Windows and Dock', line: 'Snap windows with a shortcut, a screen edge or a drag. Switch between them with previews, and hold ⌘Q so a slip doesn’t quit.' },
  { title: 'Capture and media', line: 'Screenshots you can mark up, recordings with sound, text copied from any part of the screen, a color picker, and image and video conversion.' },
  { title: 'Clipboard and files', line: 'Search and pin what you’ve copied, paste without formatting, strip tracking from links, and turn short triggers into full text.' },
  { title: 'Mouse and keyboard', line: 'Smooth or reversed wheel scrolling, shortcuts on extra mouse buttons, a three-finger middle click, and Caps Lock as a shortcut key.' },
  { title: 'Music and sound', line: 'A volume and an output for every app, synced lyrics, bars that move with what’s playing, and one mute for every microphone.' },
  { title: 'Apps and cleanup', line: 'See which apps have updates, remove one along with what it left behind, clear old caches, and manage Homebrew without a terminal.' },
  { title: 'System and displays', line: 'Brightness for every monitor, alerts for heat, memory and disk space, and the readings you choose in the menu bar.' },
];

export default function Toolbox() {
  return (
    <section id="more" className="toolbox" aria-labelledby="toolbox-title">
      <div className="frame">
        <div className="toolbox-head reveal">
          <h2 id="toolbox-title" className="h2">Everything else stays off until you want it.</h2>
          <p className="lede">More than fifty features come with NotchTune, and nearly all of them start switched off. One that’s off runs nothing and asks for nothing.</p>
        </div>
        <div className="launchers">
          <figure className="launcher reveal">
            <div className="launcher-art">
              <img
                className="shot-bar" src="/assets/shots/command-bar.webp" width={660} height={291} loading="lazy" decoding="async"
                alt="The Command Bar with “ca” typed: Calendar, Calculator, a file called Cabin plans, and a web search."
              />
            </div>
            <figcaption>
              <h3>Command Bar</h3>
              <p>Find apps, windows and files, do the math, or run a script, all from one field.</p>
            </figcaption>
          </figure>
          <figure className="launcher reveal">
            <div className="launcher-art">
              <img
                className="shot-wheel" src="/assets/shots/radial-menu.webp" width={300} height={300} loading="lazy" decoding="async"
                alt="The Radial Menu: a wheel of eight apps and actions, pointing at Play or pause."
              />
            </div>
            <figcaption>
              <h3>Radial Menu</h3>
              <p>A wheel of your apps, files and tools, right around the pointer.</p>
            </figcaption>
          </figure>
        </div>
        <ul className="toolbox-list reveal">
          {GROUPS.map((g) => (
            <li key={g.title}>
              <h3>{g.title}</h3>
              <p>{g.line}</p>
            </li>
          ))}
        </ul>
      </div>
    </section>
  );
}
