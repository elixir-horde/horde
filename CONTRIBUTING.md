# Contributing to Horde
Thank you for helping improve Horde! Bug reports, documentation improvements, tests, and code contributions are welcome.

## Reporting issues
Please include:

* Elixir, Erlang/OTP, and Horde versions.
* A description of the expected and actual behavior.
* Steps to reproduce the problem, preferably with a minimal example.
* Relevant logs, with sensitive information removed.

For security concerns, please contact the maintainers privately rather than opening a public issue.

## Setting up
Horde requires Elixir 1.14 or later. Install Elixir and Erlang/OTP, then fetch the dependencies:

```elixir
mix deps.get
```

## Running checks
Run the test suite:

```
mix test --max-cases 8
``` 

The tests start distributed Erlang nodes and require epmd and local network access.

Before submitting a pull request, run:

```elixir
mix format --check-formatted
mix compile --warnings-as-errors
```

## Submitting changes

1. Fork the repository and create a branch from master.
2. Keep changes focused and add tests for the behavior being introduced or fixed.
3. Update documentation when changing public behavior or configuration.
4. Open a pull request describing the problem, the solution, and how you tested it.
5. Link any related issues and respond to review feedback.

Horde is a distributed system. When applicable, consider how changes behave during node failures, network partitions, and eventual convergence.

License
By contributing, you agree that your contributions will be made available under the project's MIT license
