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
    api = renderer_api()
    :persistent_term.put({__MODULE__, :api}, api)
    {:ok, %Emerge.Config{output: output(), renderer: %Emerge.Config.Renderer{api: api}}}
  end

  # OpenGL when the virtio-gpu device has 3D (virgl), else Skia's CPU
  # renderer. Emerge's DRM output does not fall back by itself. The kernel
  # logs the device's features when it probes it: "[drm] features: +virgl ...".
  if Mix.target() == :host do
    defp renderer_api, do: :auto
  else
    defp renderer_api do
      {log, _} = System.cmd("dmesg", [])
      if log =~ "features: +virgl", do: :opengl, else: :raster
    end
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
          digital(now, settings.format, t),
          el([Font.size(18), Font.color(t.muted)], text(Calendar.strftime(now, "%a, %d %b %Y"))),
          el([Font.size(14), Font.color(t.muted)], text("Emerge + Solve on Nerves")),
          el([Font.size(14), Font.color(t.muted)], text(renderer_label())),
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
          second_hand(now, t),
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

  # With OpenGL the second hand sweeps: each tick animates its rotation to
  # the new second over one second. The angle counts up through the day, so
  # the hand does not turn back at :00. On the CPU renderer it jumps once a
  # second, which keeps the emulated CPU mostly idle.
  defp second_hand(now, t) do
    {seconds, _} = NaiveDateTime.to_time(now) |> Time.to_seconds_after_midnight()

    rotation =
      if :persistent_term.get({__MODULE__, :api}, :auto) == :opengl,
        do: Animation.change([Transform.rotate(seconds * 6)], 1000, :linear),
        else: Transform.rotate(seconds * 6)

    radial(rotation, @radius - 124, 124, 2, t.accent)
  end

  # A bar of the given length that starts `inset` pixels below the top of a
  # dial-sized square, turned `deg` degrees clockwise around the center.
  defp radial(deg, inset, len, thickness, color) when is_number(deg),
    do: radial(Transform.rotate(deg), inset, len, thickness, color)

  defp radial(rotation, inset, len, thickness, color) do
    el(
      [width(px(@dial)), height(px(@dial)), rotation, padding_each(inset, 0, 0, 0)],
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

  defp renderer_label do
    case :persistent_term.get({__MODULE__, :api}, :auto) do
      :opengl -> "OpenGL ES (virgl, WebGL2)"
      :raster -> "Skia on the CPU (KMS)"
      _ -> "Skia"
    end
  end

  # The text column is about 260 px wide next to the dial. "10:00:00 AM" in
  # one font size would not fit, so AM/PM is a smaller label after the time.
  defp digital(now, :h24, _t), do: time_text(Calendar.strftime(now, "%H:%M:%S"))

  defp digital(now, :h12, t) do
    row([spacing(6)], [
      time_text(Calendar.strftime(now, "%I:%M:%S")),
      el(
        [align_bottom(), padding_each(0, 0, 7, 0), Font.size(20), Font.weight(700), Font.color(t.muted)],
        text(Calendar.strftime(now, "%p"))
      )
    ])
  end

  defp time_text(string) do
    el([Font.size(40), Font.weight(700), Font.family("monospace")], text(string))
  end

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
