# Security Policy

## Supported versions

Security fixes are intended for the latest Horde release. Older releases do
not normally receive security updates; upgrading may be required.

| Version | Security updates |
| ------- | ---------------- |
| Latest release (currently 0.10.x) | Supported |
| Older releases | Not normally supported |

## Reporting a vulnerability

Please do not report suspected vulnerabilities through public issues or
pull requests.

Report them privately through the repository's
[Security Advisories](https://github.com/elixir-horde/horde/security/advisories)
page by selecting **Report a vulnerability**.

Please include:

- A description of the vulnerability and its potential impact.
- Affected Horde, Elixir, and Erlang/OTP versions.
- Cluster configuration and conditions required to reproduce it.
- Reproduction steps or a minimal example.
- Any known mitigations.

Do not include production credentials, cookies, or sensitive customer data.

## What to expect

We aim to acknowledge reports within seven days and will provide updates as
the investigation progresses. Horde is maintained by volunteers, so response
times may vary. If you have not received a response after 14 days, please
follow up in the private report.

If the report is accepted, we will coordinate a fix and disclosure with you.
If it is not considered a vulnerability, we will explain why when possible.
Please avoid public disclosure until we have agreed on a disclosure plan.

## Scope

Horde relies on Erlang distribution and assumes that nodes allowed to join
the cluster are trusted. Access to the Erlang distribution network and cookie
must be restricted.

Horde is eventually consistent: temporary inconsistencies or duplicate
processes during network partitions are not necessarily vulnerabilities.
However, please report behavior that creates an unexpected security impact.
