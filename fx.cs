using System; using System.Collections.Generic; using System.Windows; using System.Windows.Input; using System.Windows.Media;
public class M1Fx : FrameworkElement {
  class P { public double X, Y, VX, VY, Life, R; }
  public bool Back; public int Mode; public double Amount = 1; public Color Tint = Colors.Cyan;
  List<P> parts = new List<P>(); List<P> stars = new List<P>(); Random rnd = new Random();
  Point[] trail = new Point[24]; Point last; double t; bool down; DateTime prev = DateTime.MinValue;
  public M1Fx() { IsHitTestVisible = false; ClipToBounds = true; CompositionTarget.Rendering += Tick; }
  void Tick(object s, EventArgs e) {
    DateTime now = DateTime.UtcNow; if ((now - prev).TotalMilliseconds < 30) return; prev = now;
    Window w = Window.GetWindow(this);
    if (w == null || w.WindowState == WindowState.Minimized) return;
    t += 0.06; InvalidateVisual();
  }
  double Rand(double a, double b) { return a + rnd.NextDouble() * (b - a); }
  void Add(double x, double y, double vx, double vy, double r) { if (parts.Count < 400) { P p = new P(); p.X = x; p.Y = y; p.VX = vx; p.VY = vy; p.R = r; p.Life = 1; parts.Add(p); } }
  void Dot(DrawingContext dc, Brush b, double x, double y, double r, double o) { dc.PushOpacity(Math.Max(0, Math.Min(1, o))); dc.DrawEllipse(b, null, new Point(x, y), r, r); dc.Pop(); }
  void Line(DrawingContext dc, Pen pen, double x1, double y1, double x2, double y2, double o) { dc.PushOpacity(Math.Max(0, Math.Min(1, o))); dc.DrawLine(pen, new Point(x1, y1), new Point(x2, y2)); dc.Pop(); }
  protected override void OnRender(DrawingContext dc) {
    double W = ActualWidth, H = ActualHeight; if (W < 10 || H < 10) return;
    SolidColorBrush b = new SolidColorBrush(Tint); Pen pen = new Pen(b, 1.5);
    while (stars.Count < 90) { P p = new P(); p.X = Rand(0, W); p.Y = Rand(0, H); p.R = Rand(0.2, 1); p.VX = Rand(-1, 1); p.VY = Rand(-1, 1); stars.Add(p); }
    if (Back) DrawBack(dc, b, pen, W, H); else DrawMouse(dc, b, pen);
  }
  void DrawBack(DrawingContext dc, Brush b, Pen pen, double W, double H) {
    if (Mode == 0) { // aurora
      RadialGradientBrush g = new RadialGradientBrush(Tint, Color.FromArgb(0, Tint.R, Tint.G, Tint.B));
      for (int i = 0; i < 4; i++) { dc.PushOpacity(0.28); dc.DrawEllipse(g, null, new Point(W * (0.5 + 0.45 * Math.Sin(t * (0.3 + i * 0.11) + i * 2)), H * (0.5 + 0.45 * Math.Cos(t * (0.23 + i * 0.07) + i))), W * 0.38, H * 0.3); dc.Pop(); }
    } else if (Mode == 1) { // warp stars
      foreach (P s in stars) { s.R += 0.004 + s.R * 0.018; if (s.R > 1.2) { s.R = 0.05; s.VX = Rand(-1, 1); s.VY = Rand(-1, 1); }
        double x = W / 2 + s.VX * s.R * W * 0.6, y = H / 2 + s.VY * s.R * H * 0.6;
        Line(dc, pen, x, y, x - s.VX * s.R * 26, y - s.VY * s.R * 26, s.R * 0.6); }
    } else if (Mode == 2) { // synth grid
      double top = H * 0.55;
      for (int i = 0; i < 14; i++) { double f = ((i + t * 1.5) % 14) / 14; double y = top + f * f * (H - top); Line(dc, pen, 0, y, W, y, 0.05 + f * 0.35); }
      for (int i = -10; i <= 10; i++) Line(dc, pen, W / 2 + i * W * 0.03, top, W / 2 + i * W * 0.17, H, 0.2);
    } else if (Mode == 3) { // digital rain
      for (int i = 0; i < 60; i++) { P s = stars[i]; double x = i * W / 60, head = (s.Y + t * (60 + s.R * 220)) % (H + 200);
        for (int k = 0; k < 10; k++) { dc.PushOpacity(0.3 * (1 - k / 10.0)); dc.DrawRectangle(b, null, new Rect(x, head - k * 14, 4, 10)); dc.Pop(); } }
    }
  }
  void DrawMouse(DrawingContext dc, Brush b, Pen pen) {
    Window w = Window.GetWindow(this); if (w == null || !w.IsMouseOver) { parts.Clear(); return; }
    Point m = Mouse.GetPosition(this);
    bool press = Mouse.LeftButton == MouseButtonState.Pressed, click = press && !down; down = press;
    double moved = Math.Abs(m.X - last.X) + Math.Abs(m.Y - last.Y); last = m;
    if (click) for (int i = 0; i < (int)(36 * Amount); i++) { double a = Rand(0, 6.283), v = Rand(2, 9); Add(m.X, m.Y, Math.Cos(a) * v, Math.Sin(a) * v, Rand(2, 4)); }
    double gravity = 0;
    if (Mode == 0) { // comet
      Point p = m; for (int i = 0; i < trail.Length; i++) { trail[i] = new Point(trail[i].X + (p.X - trail[i].X) * 0.55, trail[i].Y + (p.Y - trail[i].Y) * 0.55);
        Line(dc, new Pen(b, 14 * Amount * (1 - i / 24.0)), p.X, p.Y, trail[i].X, trail[i].Y, 0.8 * (1 - i / 24.0)); p = trail[i]; }
    } else if (Mode == 1) { // sparks
      gravity = 0.35; if (moved > 2) for (int i = 0; i < (int)(4 * Amount); i++) Add(m.X, m.Y, Rand(-4, 4), Rand(-6, 0), Rand(1.5, 3.5));
    } else if (Mode == 2) { // constellation
      foreach (P s in stars) { s.X = (s.X + s.VX + ActualWidth) % ActualWidth; s.Y = (s.Y + s.VY + ActualHeight) % ActualHeight;
        double d = Math.Sqrt((s.X - m.X) * (s.X - m.X) + (s.Y - m.Y) * (s.Y - m.Y)); Dot(dc, b, s.X, s.Y, 2, 0.5);
        if (d < 210 * Amount) Line(dc, pen, s.X, s.Y, m.X, m.Y, 1 - d / (210 * Amount)); }
    } else if (Mode == 3) { // orbit
      for (int i = 0; i < (int)(18 * Amount); i++) { double a = t * (2 + i % 3) + i * 0.7, r = 22 + (i % 3) * 18; Dot(dc, b, m.X + Math.Cos(a) * r, m.Y + Math.Sin(a) * r, 4 - i % 3, 0.9); }
    } else if (Mode == 4) { // bubbles
      gravity = -0.08; if (rnd.NextDouble() < 0.5 * Amount) Add(m.X + Rand(-12, 12), m.Y, Rand(-1, 1), Rand(-1.5, 0), Rand(4, 12));
    } else if (Mode == 5) { // lightning
      for (int j = 0; j < (int)(4 * Amount); j++) { double a = Rand(0, 6.283); Point p = m;
        for (int i = 0; i < 5; i++) { Point q = new Point(p.X + Math.Cos(a) * 16 + Rand(-12, 12), p.Y + Math.Sin(a) * 16 + Rand(-12, 12)); Line(dc, pen, p.X, p.Y, q.X, q.Y, 1 - i * 0.18); p = q; } }
    }
    for (int i = parts.Count - 1; i >= 0; i--) { P p = parts[i]; p.X += p.VX; p.Y += p.VY; p.VY += gravity; p.Life -= 0.03;
      if (p.Life <= 0) { parts.RemoveAt(i); continue; }
      if (Mode == 4) { dc.PushOpacity(p.Life); dc.DrawEllipse(null, pen, new Point(p.X, p.Y), p.R, p.R); dc.Pop(); } else Dot(dc, b, p.X, p.Y, p.R, p.Life); }
    Dot(dc, b, m.X, m.Y, 4, 1);
  }
}
