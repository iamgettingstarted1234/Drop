# Security

Ringdrop runs entirely on your Mac and never sends files anywhere. It does run
local tools (ffmpeg, cwebp, ditto, tar) on the files you give it, and it opens
archives, so bugs in those paths matter.

If you find a security problem (for example an archive that writes outside the
folder it is unpacked into), please report it privately through GitHub's
"Report a vulnerability" button on the Security tab rather than in a public
issue. I aim to reply within a week.
