# Some tests wait out real timeouts that are part of the behavior they verify (a release
# handler giving up on a busy supervisor, a monitor's crash-detection backoff) and cannot be
# sped up without weakening what they check. They are tagged :slow and skipped by default so
# a local `mix test` stays fast; set DEPLOYEX_INCLUDE_SLOW_TESTS to run them, as CI does.
exclude = if System.get_env("DEPLOYEX_INCLUDE_SLOW_TESTS"), do: [], else: [:slow]
ExUnit.start(exclude: exclude)
