Application.put_env(:circuits_gpio, :default_backend, NervesUnkernel.GPIO.Backend)
ExUnit.start()
