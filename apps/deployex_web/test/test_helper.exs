# The tests that need a Postgres run when DEPLOYEX_TEST_DATABASE_URL points at one, as in CI:
#   docker run --rm -e POSTGRES_PASSWORD=postgres -p 5432:5432 postgres:17
#   DEPLOYEX_TEST_DATABASE_URL=ecto://postgres:postgres@localhost:5432/postgres mix test
exclude = if System.get_env("DEPLOYEX_TEST_DATABASE_URL"), do: [], else: [:postgres]

ExUnit.start(exclude: exclude)
