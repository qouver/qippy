# Security policy

## Supported versions

Only the latest minor release receives security fixes. Today that is 0.2.x.

| Version | Supported |
|---------|-----------|
| 0.2.x   | yes       |
| 0.1.x   | no        |

## Reporting a vulnerability

Please do not open a public issue for a security problem. Report it privately
with GitHub's private vulnerability reporting:
<https://github.com/qouver/qippy/security/advisories/new>

Include the Nim and qippy versions, the operating system, and a minimal input
(an archive or byte stream) that reproduces the problem. Attach the input as a
file rather than pasting it.

We aim to acknowledge a report within three business days and to publish a fix
with a GitHub security advisory and a patch release. Credit is given in the
advisory unless you ask otherwise.

## Scope

qippy decompresses and extracts data that may come from untrusted sources.
Reports are in scope when they cause memory unsafety, writes outside the
extraction destination, unbounded memory or time use for a small input, or a
crash on malformed input that the documented API should report as an error.
