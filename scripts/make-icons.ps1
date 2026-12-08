<#
.SYNOPSIS
    用 MongoDB 标志（绿叶 + mongoDB 字标）生成应用包图标 ICON.PNG (64x64) 与 ICON_256.PNG (256x256)。

.DESCRIPTION
    源图 assets/mongodb-logo.png 由脚本按官方标志用 GDI+ 复刻绘制（白底、绿叶双色、
    灰色叶柄、深色衬线字标）。按飞牛 fnOS 图标要求：sRGB、正方形画布、圆角矩形主体、
    四周留白。脚本先自动裁掉源图的白边，再把标志等比缩放居中放到白色圆角卡片上。

    如果 assets/mongodb-logo.png 存在（例如用户手工放入官方图片），直接使用它；
    否则用脚本内置绘制。两种路径产物一致。

    商标提示：MongoDB 名称与叶形标识是 MongoDB, Inc. 的商标。公开发布前请确认符合
    MongoDB 的商标使用政策，或改用自制图形。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/make-icons.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $PSScriptRoot
$packDir = Join-Path $root "fnmongodb"
$assetDir = Join-Path $root "assets"
$sourcePath = Join-Path $assetDir "mongodb-logo.png"

$source = @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;

public static class FnMongoIcon
{
    // ---- 颜色（取自用户提供的官方标志图）----
    static readonly Color LeafLight = Color.FromArgb(255, 0x3C, 0xB8, 0x64);
    static readonly Color LeafDark  = Color.FromArgb(255, 0x30, 0xA5, 0x59);
    static readonly Color StemGray  = Color.FromArgb(255, 0xB8, 0xC4, 0xC2);
    static readonly Color InkDark   = Color.FromArgb(255, 0x1B, 0x2B, 0x34);

    // 叶片半边：底点 -> 贝塞尔曲线 -> 顶点 -> 中脉直线回到底点
    private static GraphicsPath LeafHalf(float bx, float by, float tx, float ty,
        float c1x, float c1y, float c2x, float c2y)
    {
        var p = new GraphicsPath();
        p.AddBezier(bx, by, c1x, c1y, c2x, c2y, tx, ty);
        p.AddLine(tx, ty, bx, by);
        p.CloseFigure();
        return p;
    }

    // 在 1160x1000 白底画布上复刻 MongoDB 标志：上方叶片 + 叶柄，下方 mongoDB 字标
    public static void DrawSource(string dstPath)
    {
        int w = 1160, h = 1000;
        using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.White);

            float cx = w / 2f;          // 中轴
            float top = 60f;            // 叶顶
            float bottom = 620f;        // 叶底

            // 叶柄（灰色，从中脉底部延伸，不与字标重叠）
            using (var stem = new Pen(StemGray, 24f))
            {
                stem.StartCap = LineCap.Round;
                stem.EndCap = LineCap.Flat;
                g.DrawLine(stem, cx, bottom - 30f, cx + 4f, bottom + 150f);
            }

            // 叶片：左半浅绿、右半深绿（左半压在右半之上，中缝可见）
            float bx = cx - 4f;
            using (var right = LeafHalf(bx, bottom - 50f, cx + 4f, top,
                        cx + 170f, bottom - 170f, cx + 175f, top + 160f))
            using (var dark = new SolidBrush(LeafDark))
            {
                g.FillPath(dark, right);
            }
            using (var left = LeafHalf(bx, bottom - 50f, cx - 4f, top,
                        cx - 170f, bottom - 170f, cx - 175f, top + 160f))
            using (var light = new SolidBrush(LeafLight))
            {
                g.FillPath(light, left);
            }

            // 底部中缝的深色小凹口（官方标志细节）
            using (var notch = new SolidBrush(InkDark))
            {
                g.FillEllipse(notch, cx - 9f, bottom - 66f, 12f, 36f);
            }

            // 字标 mongoDB.（深色衬线，小写 mongo + 大写 DB + 句点）
            using (var font = new FontFamily("Georgia"))
            using (var ink = new SolidBrush(InkDark))
            using (var f = new Font(font, 150f, FontStyle.Regular, GraphicsUnit.Pixel))
            {
                var fmt = StringFormat.GenericDefault;
                var size = g.MeasureString("mongoDB.", f, PointF.Empty, fmt);
                g.DrawString("mongoDB.", f, ink,
                    new PointF(cx - size.Width / 2f, h - size.Height - 60f), fmt);
            }

            bmp.Save(dstPath, ImageFormat.Png);
        }
    }

    // 判断像素是否属于"非白"内容，用于自动裁边
    private static bool IsContent(Color c)
    {
        return c.A > 8 && (c.R < 245 || c.G < 245 || c.B < 245);
    }

    private static RectangleF ContentBox(Bitmap img)
    {
        int minX = img.Width, minY = img.Height, maxX = -1, maxY = -1;
        for (int y = 0; y < img.Height; y++)
        {
            for (int x = 0; x < img.Width; x++)
            {
                if (!IsContent(img.GetPixel(x, y))) continue;
                if (x < minX) minX = x;
                if (y < minY) minY = y;
                if (x > maxX) maxX = x;
                if (y > maxY) maxY = y;
            }
        }
        if (maxX < 0) return new RectangleF(0, 0, img.Width, img.Height);
        return new RectangleF(minX, minY, maxX - minX + 1, maxY - minY + 1);
    }

    private static GraphicsPath RoundRect(float x, float y, float w, float h, float r)
    {
        var p = new GraphicsPath();
        float d = r * 2;
        p.AddArc(x, y, d, d, 180, 90);
        p.AddArc(x + w - d, y, d, d, 270, 90);
        p.AddArc(x + w - d, y + h - d, d, d, 0, 90);
        p.AddArc(x, y + h - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    // 源图内容等比缩放居中放到白色圆角卡片上
    public static void Compose(string srcPath, string dstPath, int size)
    {
        using (var img = new Bitmap(srcPath))
        {
            RectangleF box = ContentBox(img);
            float s = size / 256f;

            using (var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.Clear(Color.Transparent);

                using (var body = RoundRect(8 * s, 8 * s, 240 * s, 240 * s, 52 * s))
                using (var white = new SolidBrush(Color.White))
                using (var edge = new Pen(Color.FromArgb(22, 0, 0, 0), 1 * s))
                {
                    g.FillPath(white, body);
                    g.DrawPath(edge, body);
                }

                // 标志等比缩放进 200x200 的内容区并居中
                float maxSide = 200 * s;
                float scale = Math.Min(maxSide / box.Width, maxSide / box.Height);
                float w = box.Width * scale;
                float h = box.Height * scale;
                float x = (size - w) / 2f;
                float y = (size - h) / 2f;

                g.DrawImage(img, new RectangleF(x, y, w, h), box, GraphicsUnit.Pixel);
                bmp.Save(dstPath, ImageFormat.Png);
            }
        }
    }
}
"@

if (-not ("FnMongoIcon" -as [type])) {
    Add-Type -TypeDefinition $source -ReferencedAssemblies System.Drawing
}

# 源图缺失时按官方标志复刻绘制；存在时直接使用（允许放入官方原图替换）
if (-not (Test-Path $sourcePath)) {
    New-Item -ItemType Directory -Force -Path $assetDir | Out-Null
    [FnMongoIcon]::DrawSource($sourcePath)
    Write-Host "已绘制源图 $sourcePath"
}
else {
    Write-Host "使用已有源图 $sourcePath"
}

foreach ($spec in @(
        @{ Name = "ICON.PNG"; Size = 64 },
        @{ Name = "ICON_256.PNG"; Size = 256 }
    )) {
    $outPath = Join-Path $packDir $spec.Name
    [FnMongoIcon]::Compose((Resolve-Path $sourcePath).Path, $outPath, [int]$spec.Size)
    if (-not (Test-Path $outPath)) { throw "图标生成失败：$outPath" }
    Write-Host "已生成 $outPath ($($spec.Size)x$($spec.Size))"
}
