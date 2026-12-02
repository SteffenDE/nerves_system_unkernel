import Config

Application.start(:nerves_bootstrap)

config :nerves, source_date_epoch: "1578177235"

if Mix.target() == :host do
  import_config "host.exs"
else
  import_config "target.exs"
end
