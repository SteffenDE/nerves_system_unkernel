defmodule EmergeClock.View do
  @moduledoc """
  The clock face, drawn by Emerge on the device's display.

  On the device the output is DRM/KMS (`/dev/dri/card0`) with the raster
  renderer. On the host it opens a window.

  The analog dial is built from plain elements: each tick mark and hand is a
  bar inside a square as large as the dial, and rotating that square around
  its center turns the bar around the dial's center.
  """
  use Emerge
  use Solve.Lookup

  @dial 300
  @radius div(@dial, 2)

  @impl Viewport
  def mount(_opts) do
    {:ok, %Emerge.Config{output: output(), renderer: %Emerge.Config.Renderer{api: :raster}}}
  end

  if Mix.target() == :host do
    defp output, do: %Emerge.Config.Window{title: "Emerge Clock", size: {640, 480}}
  else
    defp output, do: %Emerge.Config.DRM{card: "/dev/dri/card0"}
  end

  @impl Viewport
  def render do
    clock = solve(EmergeClock.State, :clock)
    settings = solve(EmergeClock.State, :settings)
    render(clock, settings)
  end

  # The controllers are restarting: render nothing until they are back.
  defp render(nil, _settings), do: el([width(fill()), height(fill())], none())
  defp render(_clock, nil), do: el([width(fill()), height(fill())], none())

  defp render(%{now: now}, settings) do
    t = theme(settings.theme)

    row(
      [
        width(fill()),
        height(fill()),
        padding(24),
        spacing(32),
        Background.color(t.background),
        Font.color(t.text)
      ],
      [
        el([center_y()], dial(now, t)),
        column([center_y(), width(fill()), spacing(14)], [
          el(
            [Font.size(48), Font.weight(700), Font.family("monospace")],
            text(digital(now, settings.format))
          ),
          el([Font.size(18), Font.color(t.muted)], text(Calendar.strftime(now, "%a, %d %b %Y"))),
          el([Font.size(14), Font.color(t.muted)], text("Emerge + Solve on Nerves")),
          row([spacing(10), padding_each(10, 0, 0, 0)], [
            button(
              if(settings.format == :h24, do: "12-hour", else: "24-hour"),
              event(settings, :toggle_format),
              t
            ),
            button(
              if(settings.theme == :dark, do: "Light", else: "Dark"),
              event(settings, :toggle_theme),
              t
            )
          ])
        ])
      ]
    )
  end

  defp dial(now, t) do
    seconds = now.second
    minutes = now.minute + seconds / 60
    hours = rem(now.hour, 12) + minutes / 60

    layers =
      Enum.map(0..59, &tick(&1, t)) ++
        [
          hand(hours * 30, 76, 8, t.hand),
          hand(minutes * 6, 112, 6, t.hand),
          hand(seconds * 6, 124, 2, t.accent),
          cap(t)
        ]

    el(
      [
        width(px(@dial)),
        height(px(@dial)),
        Border.rounded(@radius),
        Background.color(t.face),
        Border.width(3),
        Border.color(t.rim)
      ]
      |> Kernel.++(Enum.map(layers, &Nearby.in_front/1)),
      none()
    )
  end

  # A bar of the given length that starts `inset` pixels below the top of a
  # dial-sized square, turned `deg` degrees clockwise around the center.
  defp radial(deg, inset, len, thickness, color) do
    el(
      [width(px(@dial)), height(px(@dial)), Transform.rotate(deg), padding_each(inset, 0, 0, 0)],
      el(
        [
          width(px(thickness)),
          height(px(len)),
          center_x(),
          Border.rounded(div(thickness, 2)),
          Background.color(color)
        ],
        none()
      )
    )
  end

  defp tick(i, t) when rem(i, 5) == 0, do: radial(i * 6, 8, 18, 4, t.tick)
  defp tick(i, t), do: radial(i * 6, 8, 8, 2, t.muted)

  # Hands start at the center and point outwards: the bar ends at the center.
  defp hand(deg, len, thickness, color), do: radial(deg, @radius - len, len, thickness, color)

  defp cap(t) do
    el(
      [width(px(@dial)), height(px(@dial))],
      el(
        [
          width(px(14)),
          height(px(14)),
          center_x(),
          center_y(),
          Border.rounded(7),
          Background.color(t.accent)
        ],
        none()
      )
    )
  end

  defp digital(now, :h24), do: Calendar.strftime(now, "%H:%M:%S")
  defp digital(now, :h12), do: Calendar.strftime(now, "%I:%M:%S %p")

  defp button(label, on_press, t) do
    Input.button(
      [
        padding_xy(16, 10),
        Border.rounded(8),
        Background.color(t.button),
        Font.color(t.button_text),
        Font.size(16),
        Event.on_press(on_press)
      ],
      text(label)
    )
  end

  defp theme(:dark) do
    %{
      background: color(:slate, 950),
      face: color(:slate, 900),
      rim: color(:sky, 500),
      tick: color(:slate, 200),
      hand: color(:slate, 100),
      accent: color(:sky, 400),
      text: color(:slate, 100),
      muted: color(:slate, 400),
      button: color(:sky, 600),
      button_text: color(:white)
    }
  end

  defp theme(:light) do
    %{
      background: color(:slate, 100),
      face: color(:white),
      rim: color(:sky, 700),
      tick: color(:slate, 800),
      hand: color(:slate, 900),
      accent: color(:sky, 600),
      text: color(:slate, 900),
      muted: color(:slate, 500),
      button: color(:sky, 700),
      button_text: color(:white)
    }
  end

  @impl Solve.Lookup
  def handle_solve_updated(_updated, state), do: {:ok, Viewport.rerender(state)}
end
