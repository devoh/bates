import Config

config :bates, BatesWeb.Endpoint,
  http: [port: 4002],
  secret_key_base:
    "8d92b2f472c7deb4054a5fa64b1f1d32572f9a1495cb6e7bdbd34837fa3352d1fe70201c37ded9d7a7e7f95d67780e2877e515839f46c51fbc5a87f9f000f67e",
  server: false

# The missing file means no applications, so tests never load (or start)
# the ones in the developer's own ~/.config/bates/config.toml.
config :bates,
  config_path: "test/fixtures/nonexistent.toml",
  poll_interval: 50,
  readiness_timeout: 2_000,
  stop_grace_period: 1,
  skip_prereq_check: true

config :logger, level: :warning
