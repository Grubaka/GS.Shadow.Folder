// GS.Shadow.Folder: грифон из частиц в фиолетовой гамме (вариант LiquidGriffin из GS.File.Sorter).
// Каждая точка картинки — отдельная частица.
// Под курсором они растекаются жидкостью и медленно собираются обратно.
// Считаются только «потревоженные» частицы, поэтому в покое процессор почти не нагружается.
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace GSShadow
{
public class ShadowGriffin : Control
{
    readonly Bitmap source;
    bool frame;
    float[] sheenKey; int[] sheenOrder;   // частицы, отсортированные по диагонали блика
    int tick;
    int[] buf, bg, rest;      // кадр, фон, «спокойная» картинка
    int[] homePix;            // индекс пикселя, где частица живёт
    int W, H;

    float[] hx, hy, x, y, vx, vy, heat;
    int[] col;
    int count;

    // Активные (движущиеся) частицы
    int[] active; int activeCount; bool[] isActive;

    // Сетка для быстрого поиска частиц рядом с курсором
    const int Cell = 24;
    int gw, gh; int[] cellStart, cellItems;

    float mx = -9999, my = -9999, pmx, pmy, mvx, mvy;
    bool mouseIn, dirty = true;
    float t;
    readonly Timer timer = new Timer();
    const float Radius = 95f;
    readonly Random rnd = new Random(7);

    public ShadowGriffin(Bitmap image)
    {
        source = image;
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.Opaque | ControlStyles.OptimizedDoubleBuffer, true);
        timer.Interval = 15;
        timer.Tick += delegate { Tick(); };
        timer.Start();
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        Build(!frame);
    }

    static int Clamp(int v) { return v < 0 ? 0 : v > 255 ? 255 : v; }
    static int Rgb(int r, int g, int b) { return unchecked((int)0xFF000000) | (Clamp(r) << 16) | (Clamp(g) << 8) | Clamp(b); }

    void Build(bool intro)
    {
        if (Width < 20 || Height < 20) return;
        W = Width; H = Height;
        frame = true;
        buf = new int[W * H]; bg = new int[W * H];

        // Фон: тёмный градиент + тёплое свечение за грифоном, справа тонкая линия
        float scale = Math.Min((H * 0.94f) / source.Height, (W * 0.96f) / source.Width);
        int iw = (int)(source.Width * scale), ih = (int)(source.Height * scale);
        int ox = (W - iw) / 2, oy = H - ih - (int)(H * 0.02f);

        // Фон: тёмный фиолетовый градиент + свечение за грифоном, справа тонкая линия
        float cx = W * 0.5f, cy = oy + ih * 0.42f, rr = Math.Max(W, H) * 0.55f;
        for (int j = 0; j < H; j++)
            for (int i = 0; i < W; i++)
            {
                float k = (float)j / H;
                float dx = (i - cx) / rr, dy = (j - cy) / (rr * 1.2f);
                float glow = Math.Max(0, 1 - (dx * dx + dy * dy)); glow *= glow;
                int r = (int)(22 + 4 * k + 50 * glow), g = (int)(14 + 2 * k + 16 * glow), b = (int)(33 + 6 * k + 80 * glow);
                if (i >= W - 1) { r = 92; g = 52; b = 138; }
                bg[j * W + i] = Rgb(r, g, b);
            }
        rest = (int[])bg.Clone();

        // Масштабируем картинку один раз качественно, потом каждая точка — частица
        var scaled = new Bitmap(iw, ih, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(scaled))
        {
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.HighQuality;
            g.DrawImage(source, 0, 0, iw, ih);
        }
        var data = scaled.LockBits(new Rectangle(0, 0, iw, ih), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        var px = new int[iw * ih];
        Marshal.Copy(data.Scan0, px, 0, px.Length);
        scaled.UnlockBits(data); scaled.Dispose();

        int cap = iw * ih;
        hx = new float[cap]; hy = new float[cap]; x = new float[cap]; y = new float[cap];
        vx = new float[cap]; vy = new float[cap]; heat = new float[cap]; col = new int[cap]; homePix = new int[cap];
        count = 0;
        for (int gy = 0; gy < ih; gy++)
            for (int gx = 0; gx < iw; gx++)
            {
                int c = px[gy * iw + gx];
                int a = (c >> 24) & 255;
                if (a < 60) continue;
                int sx = ox + gx, sy = oy + gy;
                if (sx < 0 || sy < 0 || sx >= W - 2 || sy >= H - 1) continue;
                int o = sy * W + sx, bc = bg[o];
                // Смешиваем с фоном по прозрачности
                int r = (((c >> 16) & 255) * a + ((bc >> 16) & 255) * (255 - a)) / 255;
                int gg = (((c >> 8) & 255) * a + ((bc >> 8) & 255) * (255 - a)) / 255;
                int b = ((c & 255) * a + (bc & 255) * (255 - a)) / 255;
                int n = count++;
                hx[n] = sx; hy[n] = sy; homePix[n] = o;
                col[n] = Rgb(r, gg, b);
                rest[o] = col[n];
                x[n] = sx; y[n] = sy;
            }

        // Сетка по домашним позициям
        gw = W / Cell + 1; gh = H / Cell + 1;
        cellStart = new int[gw * gh + 1];
        for (int i = 0; i < count; i++) cellStart[((int)hy[i] / Cell) * gw + (int)hx[i] / Cell + 1]++;
        for (int i = 0; i < gw * gh; i++) cellStart[i + 1] += cellStart[i];
        var fill = new int[gw * gh];
        cellItems = new int[count];
        for (int i = 0; i < count; i++)
        {
            int cIdx = ((int)hy[i] / Cell) * gw + (int)hx[i] / Cell;
            cellItems[cellStart[cIdx] + fill[cIdx]++] = i;
        }

        sheenKey = new float[count]; sheenOrder = new int[count];
        for (int i = 0; i < count; i++) { sheenKey[i] = hx[i] * 0.7f + hy[i] * 0.5f; sheenOrder[i] = i; }
        Array.Sort(sheenKey, sheenOrder);

        active = new int[count]; isActive = new bool[count]; activeCount = 0;
        if (intro)
        {
            // Появление: частицы «натекают» снизу и собираются в фигуру
            for (int i = 0; i < count; i++)
            {
                x[i] = hx[i] + (float)(rnd.NextDouble() - 0.5) * 160;
                y[i] = H + 20 + (float)rnd.NextDouble() * H * 0.6f;
                heat[i] = 1f;
                Activate(i);
            }
        }
        dirty = true;
    }

    void Activate(int i)
    {
        if (isActive[i]) return;
        isActive[i] = true;
        active[activeCount++] = i;
    }

    protected override void OnMouseMove(MouseEventArgs e) { mx = e.X; my = e.Y; mouseIn = true; base.OnMouseMove(e); }
    protected override void OnMouseLeave(EventArgs e) { mouseIn = false; base.OnMouseLeave(e); }

    void Tick()
    {
        if (buf == null || !Visible) return;
        tick++;
        var f = FindForm();
        if (f != null && f.WindowState == FormWindowState.Minimized) return;
        t += 0.016f;

        mvx = mvx * 0.7f + (mx - pmx) * 0.3f; mvy = mvy * 0.7f + (my - pmy) * 0.3f;
        pmx = mx; pmy = my;
        if (Math.Abs(mvx) > 40 || Math.Abs(mvy) > 40) { mvx = 0; mvy = 0; }

        // Курсор будит спящие частицы рядом с собой
        if (mouseIn)
        {
            int c0 = Math.Max(0, (int)((mx - Radius) / Cell)), c1 = Math.Min(gw - 1, (int)((mx + Radius) / Cell));
            int r0 = Math.Max(0, (int)((my - Radius) / Cell)), r1 = Math.Min(gh - 1, (int)((my + Radius) / Cell));
            float R2 = Radius * Radius;
            for (int r = r0; r <= r1; r++)
                for (int c = c0; c <= c1; c++)
                {
                    int cell = r * gw + c;
                    for (int k = cellStart[cell]; k < cellStart[cell + 1]; k++)
                    {
                        int i = cellItems[k];
                        if (isActive[i]) continue;
                        float dx = x[i] - mx, dy = y[i] - my;
                        if (dx * dx + dy * dy < R2) Activate(i);
                    }
                }
        }

        // Блик жидкого металла: проходит по фигуре раз в ~7 секунд
        float cyc = t % 8f;
        bool sheenOn = cyc < 2.4f;
        if (activeCount == 0 && !sheenOn && !dirty) return;
        // Если двигается только блик — хватит 30 кадров в секунду
        if (activeCount == 0 && sheenOn && (tick & 1) == 1) return;
        dirty = sheenOn;

        Array.Copy(rest, buf, buf.Length);

        // Блик рисуем на спокойной картинке
        if (sheenOn)
        {
            float sweep = (cyc / 2.4f * 1.3f - 0.15f) * (W * 0.7f + H * 0.5f);
            int lo = Array.BinarySearch(sheenKey, sweep - 63f); if (lo < 0) lo = ~lo;
            for (int q = lo; q < count && sheenKey[q] < sweep + 63f; q++)
            {
                int i = sheenOrder[q];
                float band = sheenKey[q] - sweep;
                float sh = (1 - band * band / 4000f) * 0.42f;
                int o = homePix[i], c = buf[o];
                int r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
                buf[o] = Rgb(r + (int)((255 - r) * sh * 0.5f), g + (int)(Math.Max(0, 215 - g) * sh * 0.45f), b + (int)((255 - b) * sh * 0.6f));
            }
        }

        // Активные частицы: убираем с «дома», считаем движение, рисуем на новом месте
        for (int a = 0; a < activeCount; a++) { int i = active[a]; buf[homePix[i]] = bg[homePix[i]]; }

        float RR = Radius * Radius;
        for (int a = 0; a < activeCount; a++)
        {
            int i = active[a];
            float px = x[i], py = y[i], h = heat[i];
            if (mouseIn)
            {
                float dx = px - mx, dy = py - my, d2 = dx * dx + dy * dy;
                if (d2 < RR)
                {
                    float d = (float)Math.Sqrt(d2) + 0.001f;
                    float k = 1 - d / Radius; k *= k;
                    float nx = dx / d, ny = dy / d;
                    float ang = (float)(Math.Sin(hx[i] * 0.031f + t * 1.7f) + Math.Cos(hy[i] * 0.027f - t * 1.3f)) * 3f;
                    vx[i] += (nx * 2.0f - ny * 1.5f + (float)Math.Cos(ang) * 1.1f + mvx * 0.35f) * k;
                    vy[i] += (ny * 2.0f + nx * 1.5f + (float)Math.Sin(ang) * 1.1f + mvy * 0.35f) * k;
                    h = Math.Min(1f, h + k * 0.5f);
                }
            }
            float ex = hx[i] - px, ey = hy[i] - py;
            float disp = Math.Abs(ex) + Math.Abs(ey);
            if (disp > 1.5f)
            {
                float a2 = (float)(Math.Sin(px * 0.02f + t) + Math.Cos(py * 0.023f - t * 0.8f)) * 2.5f;
                float fl = Math.Min(1f, disp * 0.02f) * 0.35f;
                vx[i] += (float)Math.Cos(a2) * fl; vy[i] += (float)Math.Sin(a2) * fl;
            }
            vx[i] = (vx[i] + ex * 0.010f) * 0.91f;
            vy[i] = (vy[i] + ey * 0.010f) * 0.91f;
            px += vx[i]; py += vy[i];
            h *= 0.965f;

            bool settled = disp < 0.5f && Math.Abs(vx[i]) < 0.04f && Math.Abs(vy[i]) < 0.04f && h < 0.03f;
            if (settled && !(mouseIn && (px - mx) * (px - mx) + (py - my) * (py - my) < RR))
            {
                x[i] = hx[i]; y[i] = hy[i]; vx[i] = 0; vy[i] = 0; heat[i] = 0;
                isActive[i] = false;
                active[a] = active[--activeCount]; a--;
                buf[homePix[i]] = rest[homePix[i]];
                continue;
            }
            x[i] = px; y[i] = py; heat[i] = h;

            int ix = (int)px, iy = (int)py;
            if (ix < 0 || iy < 0 || ix >= W - 2 || iy >= H - 1) continue;
            int c = col[i];
            int o = iy * W + ix;
            if (h < 0.04f && disp < 1.5f) { buf[o] = c; continue; }
            // В движении — раскалённая светящаяся капля
            int r = ((c >> 16) & 255) + (int)(h * 150), g = ((c >> 8) & 255) + (int)(h * 60), b = (c & 255) + (int)(h * 200);
            Add(o, r, g, b, 0.85f);
            Add(o + 1, r, g, b, 0.3f);
        }

        Invalidate();
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BITMAPINFOHEADER
    {
        public int biSize, biWidth, biHeight; public short biPlanes, biBitCount;
        public int biCompression, biSizeImage, biXPelsPerMeter, biYPelsPerMeter, biClrUsed, biClrImportant;
    }
    [DllImport("gdi32.dll")]
    static extern int SetDIBitsToDevice(IntPtr hdc, int x, int y, uint w, uint h, int sx, int sy, uint start, uint lines, int[] bits, ref BITMAPINFOHEADER bmi, uint usage);

    void Add(int o, int r, int g, int b, float k)
    {
        int c = buf[o];
        buf[o] = Rgb(((c >> 16) & 255) + (int)(r * k), ((c >> 8) & 255) + (int)(g * k), (c & 255) + (int)(b * k));
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        if (!frame) { e.Graphics.Clear(Color.FromArgb(35, 20, 52)); return; }
        // Быстрый вывод массива пикселей прямо на экран (GDI)
        var bi = new BITMAPINFOHEADER { biSize = 40, biWidth = W, biHeight = -H, biPlanes = 1, biBitCount = 32 };
        IntPtr hdc = e.Graphics.GetHdc();
        try { SetDIBitsToDevice(hdc, 0, 0, (uint)W, (uint)H, 0, 0, 0, (uint)H, buf, ref bi, 0); }
        finally { e.Graphics.ReleaseHdc(hdc); }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) timer.Dispose();
        base.Dispose(disposing);
    }
}
}
