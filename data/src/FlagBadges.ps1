# Game Icons Studio - Flag badge rendering support
# The renderer is compiled once per app run. It uses only .NET System.Drawing.
if (-not ('GIS.FlagBadgeRenderer' -as [type])) {
    $flagRendererSource = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

namespace GIS {
    public static class FlagBadgeRenderer {
        private static Color Hex(string value, Color fallback) {
            try { return ColorTranslator.FromHtml(value); } catch { return fallback; }
        }
        private static void Rect(Graphics g, string color, float x, float y, float w, float h) {
            using (SolidBrush b = new SolidBrush(Hex(color, Color.White))) g.FillRectangle(b, x, y, w, h);
        }
        private static void Star(Graphics g, float cx, float cy, float r, string color) {
            PointF[] p = new PointF[10];
            for (int i = 0; i < 10; i++) {
                double a = -Math.PI / 2 + i * Math.PI / 5;
                double rr = (i % 2 == 0) ? r : r * .382;
                p[i] = new PointF(cx + (float)(rr * Math.Cos(a)), cy + (float)(rr * Math.Sin(a)));
            }
            using (SolidBrush b = new SolidBrush(Hex(color, Color.White))) g.FillPolygon(b, p);
        }
        private static void Line(Graphics g, string color, float width, float x1, float y1, float x2, float y2) {
            using (Pen p = new Pen(Hex(color, Color.White), width)) g.DrawLine(p, x1, y1, x2, y2);
        }
        private static Bitmap Flag(string code) {
            Bitmap b = new Bitmap(256, 256, PixelFormat.Format32bppArgb);
            using (Graphics g = Graphics.FromImage(b)) {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.Clear(Color.Transparent);
                switch ((code ?? "TR").ToUpperInvariant()) {
                    case "TR":
                        Rect(g,"#D61E2A",0,0,256,256);
                        using (SolidBrush w=new SolidBrush(Color.White))
                        using (SolidBrush r=new SolidBrush(Hex("#D61E2A",Color.Red))) {
                            g.FillEllipse(w,48,72,116,116); g.FillEllipse(r,75,58,108,116);
                        }
                        Star(g,184,128,34,"#FFFFFF"); break;
                    case "US":
                        Rect(g,"#FFFFFF",0,0,256,256);
                        for(int i=0;i<13;i+=2) Rect(g,"#B22234",0,i*256f/13,256,256f/13);
                        Rect(g,"#3C3B6E",0,0,118,138);
                        using(SolidBrush w=new SolidBrush(Color.White))
                            for(int y=0;y<5;y++) for(int x=0;x<6;x++) g.FillEllipse(w,10+x*18,10+y*24,5,5);
                        break;
                    case "GB":
                        Rect(g,"#012169",0,0,256,256);
                        Line(g,"#FFFFFF",52,0,0,256,256); Line(g,"#FFFFFF",52,256,0,0,256);
                        Line(g,"#C8102E",22,0,0,256,256); Line(g,"#C8102E",22,256,0,0,256);
                        Line(g,"#FFFFFF",68,128,0,128,256); Line(g,"#FFFFFF",68,0,128,256,128);
                        Line(g,"#C8102E",34,128,0,128,256); Line(g,"#C8102E",34,0,128,256,128); break;
                    case "DE": Rect(g,"#000000",0,0,256,85.4f);Rect(g,"#DD0000",0,85.3f,256,85.4f);Rect(g,"#FFCE00",0,170.6f,256,85.4f);break;
                    case "FR": Rect(g,"#0055A4",0,0,85.4f,256);Rect(g,"#FFFFFF",85.3f,0,85.4f,256);Rect(g,"#EF4135",170.6f,0,85.4f,256);break;
                    case "IT": Rect(g,"#009246",0,0,85.4f,256);Rect(g,"#FFFFFF",85.3f,0,85.4f,256);Rect(g,"#CE2B37",170.6f,0,85.4f,256);break;
                    case "ES": Rect(g,"#AA151B",0,0,256,64);Rect(g,"#F1BF00",0,64,256,128);Rect(g,"#AA151B",0,192,256,64);Rect(g,"#AA151B",83,100,11,58);break;
                    case "PT": Rect(g,"#006600",0,0,102,256);Rect(g,"#FF0000",102,0,154,256);Star(g,128,128,27,"#FFCC00");break;
                    case "JP":
                        Rect(g,"#FFFFFF",0,0,256,256);
                        using(SolidBrush r=new SolidBrush(Hex("#BC002D",Color.Red))) g.FillEllipse(r,66,66,124,124);
                        break;
                    case "CN":
                        Rect(g,"#DE2910",0,0,256,256);Star(g,74,72,34,"#FFDE00");
                        Star(g,128,42,12,"#FFDE00");Star(g,151,70,12,"#FFDE00");Star(g,151,101,12,"#FFDE00");break;
                    case "UA": Rect(g,"#0057B7",0,0,256,128);Rect(g,"#FFD700",0,128,256,128);break;
                    case "PL": Rect(g,"#FFFFFF",0,0,256,128);Rect(g,"#DC143C",0,128,256,128);break;
                    case "NL": Rect(g,"#AE1C28",0,0,256,85.4f);Rect(g,"#FFFFFF",0,85.3f,256,85.4f);Rect(g,"#21468B",0,170.6f,256,85.4f);break;
                    case "BR":
                        Rect(g,"#009739",0,0,256,256);
                        using(GraphicsPath d=new GraphicsPath()) using(SolidBrush y=new SolidBrush(Hex("#FFDF00",Color.Yellow))) using(SolidBrush bl=new SolidBrush(Hex("#002776",Color.Blue))) {
                            d.AddPolygon(new PointF[]{new PointF(128,26),new PointF(236,128),new PointF(128,230),new PointF(20,128)});
                            g.FillPath(y,d);g.FillEllipse(bl,77,77,102,102);
                        } break;
                    case "CA":
                        Rect(g,"#FFFFFF",0,0,256,256);Rect(g,"#D80621",0,0,64,256);Rect(g,"#D80621",192,0,64,256);Star(g,128,128,48,"#D80621");break;
                    case "IN":
                        Rect(g,"#FF9933",0,0,256,85.4f);Rect(g,"#FFFFFF",0,85.3f,256,85.4f);Rect(g,"#138808",0,170.6f,256,85.4f);
                        using(Pen p=new Pen(Hex("#000080",Color.Navy),6)) g.DrawEllipse(p,105,105,46,46);break;
                    case "AU":
                        Rect(g,"#00008B",0,0,256,256);Rect(g,"#FFFFFF",0,0,126,126);Rect(g,"#C8102E",0,0,126,126);
                        Star(g,181,75,24,"#FFFFFF");Star(g,212,143,17,"#FFFFFF");Star(g,164,188,16,"#FFFFFF");break;
                    case "KR":
                        Rect(g,"#FFFFFF",0,0,256,256);
                        using(SolidBrush r=new SolidBrush(Hex("#CD2E3A",Color.Red)))
                        using(SolidBrush bl=new SolidBrush(Hex("#0047A0",Color.Blue))) {
                            g.FillEllipse(r,86,78,84,84);g.FillEllipse(bl,86,118,84,60);
                            g.FillEllipse(r,107,98,42,42);g.FillEllipse(bl,107,78,42,42);
                        } break;
                    case "IE": Rect(g,"#169B62",0,0,85.4f,256);Rect(g,"#FFFFFF",85.3f,0,85.4f,256);Rect(g,"#FF883E",170.6f,0,85.4f,256);break;
                    case "CH": Rect(g,"#D52B1E",0,0,256,256);Rect(g,"#FFFFFF",105,58,46,140);Rect(g,"#FFFFFF",58,105,140,46);break;
                    default: Rect(g,"#D61E2A",0,0,256,256);Star(g,128,128,58,"#FFFFFF");break;
                }
            }
            return b;
        }
        private static GraphicsPath Shape(RectangleF r, string shape) {
            GraphicsPath p=new GraphicsPath();
            if((shape??"circle")=="circle") p.AddEllipse(r);
            else if(shape=="rounded" || shape=="pill") {
                float radius = Math.Min(r.Width, r.Height) * (shape == "pill" ? 0.5f : 0.24f);
                float d = radius * 2;
                p.AddArc(r.X,r.Y,d,d,180,90);p.AddArc(r.Right-d,r.Y,d,d,270,90);
                p.AddArc(r.Right-d,r.Bottom-d,d,d,0,90);p.AddArc(r.X,r.Bottom-d,d,d,90,90);p.CloseFigure();
            } else p.AddRectangle(r);
            return p;
        }
        public static void Draw(Graphics g,int canvasSize,string country,double sizePercent,int opacity,double offsetPercent,string shape,string position,double borderWidthPercent,string borderColor,bool shadow) {
            if(g==null || canvasSize<1) return;
            string[] allowed={"TR","US","GB","DE","FR","IT","ES","PT","JP","CN","UA","PL","NL","BR","CA","IN","AU","KR","IE","CH"};
            country=(country??"TR").ToUpperInvariant();if(Array.IndexOf(allowed,country)<0)country="TR";
            sizePercent=Math.Max(8,Math.Min(30,sizePercent));opacity=Math.Max(20,Math.Min(100,opacity));
            offsetPercent=Math.Max(1,Math.Min(12,offsetPercent));borderWidthPercent=Math.Max(0,Math.Min(8,borderWidthPercent));
            shape=(shape??"circle").ToLowerInvariant();if(shape!="circle"&&shape!="rounded"&&shape!="square"&&shape!="pill")shape="circle";
            position=(position??"bottom-right").ToLowerInvariant();
            if(position!="bottom-right"&&position!="bottom-left"&&position!="top-right"&&position!="top-left")position="bottom-right";
            int badge=Math.Max(8,(int)Math.Round(canvasSize*sizePercent/100.0)),margin=(int)Math.Round(canvasSize*offsetPercent/100.0);
            float x=position.EndsWith("right")?canvasSize-margin-badge:margin;
            float y=position.StartsWith("top")?margin:canvasSize-margin-badge;
            using(GraphicsPath clip=Shape(new RectangleF(x,y,badge,badge),shape)) {
                if(shadow) for(int i=3;i>=1;i--) using(SolidBrush sb=new SolidBrush(Color.FromArgb(12+4*(3-i),0,0,0)))
                    using(GraphicsPath sp=Shape(new RectangleF(x-i,y+i+1,badge+2*i,badge+2*i),shape)) g.FillPath(sb,sp);
                using(Bitmap art=Flag(country)) {
                    GraphicsState state=g.Save();
                    try {
                        g.SetClip(clip);
                        using(ImageAttributes ia=new ImageAttributes()) {
                            ColorMatrix cm=new ColorMatrix();cm.Matrix33=opacity/100f;ia.SetColorMatrix(cm);
                            g.DrawImage(art,new Rectangle((int)x,(int)y,badge,badge),0,0,art.Width,art.Height,GraphicsUnit.Pixel,ia);
                        }
                    } finally {g.Restore(state);}
                }
                if(borderWidthPercent>0) {
                    Color col=Hex(borderColor,Color.White);
                    using(Pen pen=new Pen(Color.FromArgb((int)(220*opacity/100.0),col),Math.Max(1f,(float)(badge*borderWidthPercent/100.0)))) {
                        pen.Alignment=PenAlignment.Inset;g.DrawPath(pen,clip);
                    }
                }
            }
        }
    }
}
'@
    $flagRendererReferences = New-Object System.Collections.Generic.List[string]
    $flagRendererReferences.Add([System.Drawing.Bitmap].Assembly.Location)
    $flagRendererReferences.Add([System.Drawing.Color].Assembly.Location)
    # .NET 10 forwards parts of GDI+ to a separate implementation assembly.
    # It is not present on the .NET Framework used by Windows PowerShell 5.1.
    foreach ($assemblyName in @('System.Private.Windows.GdiPlus','System.Private.Windows.Core')) {
        try {
            $gdiPlusImplementation = [System.Reflection.Assembly]::Load($assemblyName)
            if ($gdiPlusImplementation -and -not [string]::IsNullOrWhiteSpace($gdiPlusImplementation.Location)) {
                $flagRendererReferences.Add($gdiPlusImplementation.Location)
            }
        } catch { }
    }
    $flagRendererReferences = @($flagRendererReferences | Select-Object -Unique)
    Add-Type -TypeDefinition $flagRendererSource -ReferencedAssemblies $flagRendererReferences -ErrorAction Stop
}

function Draw-FlagBadgeOverlay {
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics,[Parameter(Mandatory)][int]$CanvasSize,[Parameter(Mandatory)]$Settings)
    $country='TR';$size=15.5;$opacity=66;$offset=5;$shape='circle';$position='bottom-right';$border=3.2;$color='#FFFFFF';$shadow=$true
    try{if($Settings.country){$country=[string]$Settings.country}}catch{}
    try{if($null -ne $Settings.sizePercent){$size=[double]$Settings.sizePercent}}catch{}
    try{if($null -ne $Settings.opacity){$opacity=[int]$Settings.opacity}}catch{}
    try{if($null -ne $Settings.offsetPercent){$offset=[double]$Settings.offsetPercent}}catch{}
    try{if($Settings.shape){$shape=[string]$Settings.shape}}catch{}
    try{if($Settings.position){$position=[string]$Settings.position}}catch{}
    try{if($null -ne $Settings.borderWidthPercent){$border=[double]$Settings.borderWidthPercent}}catch{}
    try{if($Settings.borderColor){$color=[string]$Settings.borderColor}}catch{}
    try{if($null -ne $Settings.shadow){$shadow=[bool]$Settings.shadow}}catch{}
    [GIS.FlagBadgeRenderer]::Draw($Graphics,$CanvasSize,$country,$size,$opacity,$offset,$shape,$position,$border,$color,$shadow)
}
