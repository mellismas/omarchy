# Hardware Authentication

You don't have to type your password every time. Omarchy can authenticate you with your laptop's fingerprint sensor, a FIDO2 security key, or your face through an infrared camera. All three are set up from the Omarchy menu (`Super + Space`).

| | Fingerprint | FIDO2 key | Face |
| --- | --- | --- | --- |
| Unlock from the lock screen | Yes | No | Yes |
| `sudo` in the terminal | Yes | Yes | No |
| System authorization prompts | Yes | Yes | No |

### Fingerprint authentication

Run _Setup > Security > Fingerprint_ in the Omarchy menu. That opens a full-screen fingerprint that fills in as you touch the sensor. Behind it, Omarchy installs the fingerprint package, collects your print, and verifies it.

From then on, you can use your fingerprint to unlock from the lock screen (which you can trigger with `Super + Ctrl + L`), enter sudo mode, and authorize system prompts.

A few things to know:

- Once the lock screen has turned the display off, the sensor rests to save power, so wake the screen with any key or the touchpad before touching it.
- When your laptop lid is closed, the fingerprint prompt is skipped automatically, so you go straight to the password prompt instead of waiting on a sensor you can't reach.
- If you otherwise need to work on an external keyboard that doesn't have a sensor, hit `Ctrl + C` when `sudo` prompts for your fingerprint.

Remove fingerprint authentication with _Remove > Security > Fingerprint_.

### FIDO2 authentication

If you're using a FIDO2 device, set it up with _Setup > Security > Fido2_. It covers `sudo` and system authorization prompts, but not unlocking your computer.

Remove it with _Remove > Security > Fido2_.

### Face authentication

If your laptop has an infrared camera whose illuminator the kernel can drive, you can unlock the lock screen by looking at it. Today that means an Intel IPU3 laptop with an ov7251 IR sensor on a kernel carrying the ov7251 strobe patch, which the stock Omarchy kernel doesn't have yet; USB (UVC) IR modules aren't supported. Run _Setup > Security > Face > Enroll_: the entry appears only when a supported camera is detected. Setup installs the `omarchy-faceauth` and `omarchy-faceauth-models` packages first, then asks `faceauth doctor` whether it can open the camera and drive the illuminator. If not, it stops there, before it starts the face service, enrolls you or changes any PAM configuration. Otherwise it walks you through enrolling your face in a window that never shows or keeps a picture of you, verifies it, and from then on the lock screen (`Super + Ctrl + L`) opens when you look at the camera.

A color webcam won't do: it can't see in the dark and a photo fools it. The IR camera refuses a paper print by how differently paper and skin reflect its own light, and in testing a phone or screen held up to it has read as glare, not a face. It can't tell a look-alike or a 3D mask from you, so keep a strong password behind it; every failure falls back to the password. The [FaceAuth README](https://github.com/mellismas/omarchy-faceauth) lists what it resists and what it doesn't.

Your enrollment is a set of numbers derived from your face, never images, kept root-only and sealed to the TPM when the machine has one. _Setup > Security > Face_ also holds _Add Look_, _Tune Gestures_ and _Status_ (`faceauth doctor`).

Remove face authentication with _Remove > Security > Face_.
