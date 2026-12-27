import math,sys
# Broad bands of folded paper in ginger tones, light from the top left. Pure function of the numbers below.
W,H=1600,1200
def band(i,n,dark):
    t=i/(n-1)
    y0=-260+i*150
    pts=[]
    for k in range(0,9):
        x=-120+k*(W+240)/8
        y=y0+ 165*math.sin(k*0.62+i*0.34)+ 38*math.sin(k*1.25+i*0.8)+ (x/W)*(-300)+300
        pts.append((x,y))
    # smooth: the direction at each point follows from its neighbours
    def slope(a):
        l=pts[max(a-1,0)]; r=pts[min(a+1,len(pts)-1)]
        return (r[1]-l[1])/(r[0]-l[0])
    d=f"M{pts[0][0]:.0f} {pts[0][1]:.0f}"
    for a in range(1,len(pts)):
        (x0,y0_),(x1,y1)=pts[a-1],pts[a]
        c=(x1-x0)/3
        d+=f"C{x0+c:.0f} {y0_+slope(a-1)*c:.0f} {x1-c:.0f} {y1-slope(a)*c:.0f} {x1:.0f} {y1:.0f}"
    return d+f"L{W+120} {H+400}L-120 {H+400}Z"
def mix(a,b,t): return tuple(round(a[j]+(b[j]-a[j])*t) for j in range(3))
def hexa(c): return '#%02x%02x%02x'%c
def make(dark):
    n=11
    light=[(255,236,214),(255,214,170),(253,184,122),(246,148,78),(226,108,45),(186,74,30)]
    night=[(122,58,30),(104,45,25),(84,35,23),(64,27,21),(46,20,18),(30,14,15)]
    ramp=night if dark else light
    def col(t):
        p=t*(len(ramp)-1); i=min(int(p),len(ramp)-2); return mix(ramp[i],ramp[i+1],p-i)
    out=[f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" preserveAspectRatio="xMidYMid slice"><defs>']
    body=[]
    # stripes: the order jumps between light and deep, the way fur does
    order=[0.05,0.42,0.18,0.62,0.28,0.78,0.36,0.9,0.5,1.0,0.7]
    for i in range(n):
        c=col(order[i]); hi=mix(c,(255,250,240) if not dark else (255,190,140),0.30 if not dark else 0.16); lo=mix(c,(120,40,10) if not dark else (8,4,6),0.22 if not dark else 0.4)
        out.append(f'<linearGradient id="g{i}" x1="0" y1="0" x2=".55" y2="1"><stop offset="0" stop-color="{hexa(hi)}"/><stop offset=".38" stop-color="{hexa(c)}"/><stop offset="1" stop-color="{hexa(lo)}"/></linearGradient>')
        d=band(i,n,dark)
        sh=mix(c,(90,28,6) if not dark else (0,0,0),0.55)
        # a soft shade under each fold, made of three wider and fainter lines, so no filter is needed
        for w,o in ((72,.022),(62,.022),(52,.026),(43,.03),(34,.034),(26,.038),(18,.044),(11,.05),(5,.06)): body.append(f'<path d="{d}" fill="none" stroke="{hexa(sh)}" stroke-width="{w}" stroke-opacity="{o}"/>')
        body.append(f'<path d="{d}" fill="url(#g{i})"/>')
        body.append(f'<path d="{d}" fill="none" stroke="{hexa(mix(hi,(255,255,255),.45 if not dark else .12))}" stroke-width="2" stroke-opacity=".55"/>')
    base=hexa(col(0.02))
    return ''.join(out)+f'</defs><rect width="{W}" height="{H}" fill="{base}"/>'+''.join(body)+'</svg>'
open('art.svg','w').write(make(False)); open('art-dark.svg','w').write(make(True))
