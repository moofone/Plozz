# Builds ../live-tv-liquid-glass.html from template.html plus the artwork, schedule and logo data beside it.
# Edit template.html, never the built file: building overwrites it.
import os
HERE = os.path.dirname(os.path.abspath(__file__))
src = lambda n: open(os.path.join(HERE, n)).read()
t=src('template.html')
def rep(a,b):
    global t
    assert t.count(a)==1, a
    t=t.replace(a,b)
art=src('art.js')
sched=src('sched.js')
sched=sched.replace('const SCHED = {\n','const SCHED = {\n  paramount:[P("18:00",60,"The Crossing","S2 · E3","A border agent follows a lead that leads straight back to her own unit."),P("19:00",60,"Kingsport","S1 · E6"),P("20:00",60,"Red Mesa","S1 · E2"),P("21:00",60,"Night Watch","S3 · E1")],\n',1)
assert 'paramount:' in sched
sched=sched.replace('P("25:30",120,"Fight Night: Classics","Boxing"),','P("25:30",120,"Fight Night: Classics","Boxing"),P("27:30",60,"Motorsport Today","Magazine"),P("28:30",90,"Formula 1: Qualifying","Replay"),P("30:00",60,"Sports Desk","News"),',1)
assert 'Motorsport Today' in sched
sched=sched.replace('P("21:00",60,"Tennis Highlights")','P("21:00",60,"Tennis Highlights","Highlights"),P("22:00",60,"Tennis Tonight","Magazine"),P("23:00",120,"ATP Masters: Quarter-finals","Replay")',1)
assert 'Tennis Tonight' in sched
sched=sched.replace('P("21:00",60,"Golf Highlights")','P("21:00",60,"Golf Highlights","Highlights"),P("22:00",60,"The Golf Show","Magazine"),P("23:00",120,"PGA Tour: Third Round","Replay")',1)
assert 'The Golf Show' in sched
logos=src('logos.js')
t=t.replace('/*__ART__*/',art).replace('/*__SCHED__*/',sched).replace('/*__LOGOS__*/',logos)
open(os.path.join(HERE, '..', 'live-tv-liquid-glass.html'),'w').write(t)
print(len(t))
