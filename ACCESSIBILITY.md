# Accessibility

Horde is an Elixir library without a graphical interface. Accessibility
matters for its documentation, examples, and contribution process. We want
people with different abilities and ways of working to be able to learn about,
use, and contribute to Horde.

## Priorities

We aim to make project-owned documentation clear and usable with keyboard
navigation and assistive technologies. We prioritize readable language,
descriptive links, useful headings, and text alternatives for images.

We have not formally evaluated Horde's documentation for conformance with an
accessibility standard.

## Contributor expectations

When contributing documentation or other user-facing content:

- Use clear language and descriptive headings and links.
- Provide meaningful alternative text for images.
- Avoid relying on color or images alone to convey information.
- When practical, check that content remains understandable using a keyboard
  or screen reader.
- Describe any accessibility checks performed in the pull request.

The project does not currently have dedicated accessibility checks in CI.

## Reporting accessibility issues

Please [open an issue](https://github.com/elixir-horde/horde/issues/new)
to report a barrier or request help. You may ask someone you trust to submit
the report on your behalf.

Useful details include the task you were trying to complete, a link to the
affected content, what happened, and the tools you were using. Screenshots
and recordings are optional. You do not need to disclose a disability.

### Severity

Maintainers will prioritize reports according to their impact, including
whether a barrier prevents someone from completing a task and whether a
workaround exists. Reporters do not need to assign a severity level.

### How we respond

Maintainers will review reports and share updates as work progresses. When
possible, we will suggest a workaround and invite the reporter to verify a
fix. Response and resolution times may vary.

## Ownership and maintenance

Horde maintainers are responsible for reviewing accessibility reports and
improving project-owned content. We aim to revisit this statement annually
and when significant accessibility feedback or documentation changes arise.

## Supported environments

Horde runs on Elixir and Erlang/OTP. Its documentation and contribution
process are hosted through services such as HexDocs and GitHub. We have not
published a tested matrix of browsers, operating systems, or assistive
technologies.

## Known limitations

No formal accessibility evaluation has been completed. An absence of
documented issues does not mean that no barriers exist. Please report any
barrier you encounter, including problems with content hosted on third-party
platforms; we will investigate what we can address or report upstream.

## Feedback and improvements

Suggestions for improving this statement are welcome through issues or pull
requests. Please use the reporting process above for active accessibility
barriers.
