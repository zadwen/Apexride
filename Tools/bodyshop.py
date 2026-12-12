"""Offline original mesh source for Apex Ridge. Run from repository root with
Python 3, numpy, scipy and usd-core. Only prebuilt USDZ files ship to iOS.
Coordinates are metres, +Y up and +Z forward. Materials are batched by name.
"""
from pathlib import Path
import math, tempfile, sys, json, struct
import numpy as np
from scipy.interpolate import PchipInterpolator
# `python Tools/bodyshop.py --glb` writes the same meshes as binary glTF to
# web/assets/cars for the browser build. That mode needs only numpy and scipy.
GLB = '--glb' in sys.argv
if not GLB:
    from pxr import Usd, UsdGeom, UsdShade, UsdUtils, Gf, Sdf, Vt

# Vehicle frame = chassis frame of the game: ground at y=-0.586, wheel centres
# at y=-0.241, axles at z=+-wheelbase/2, wheels at x=+-(width/2-0.135).
GROUND=-.586
WHEEL_Y=.345+GROUND
ARCH=.368
# Side-view curves use z as a fraction of half length (+1 = nose) and heights in
# metres above the ground. zw/za/zc/zb: windscreen base, roof front, roof rear,
# backlight base. zq: rear end of the side glass. P: plan half-width / (W/2).
CARS = [
    dict(id="velocita",L=4.45,W=1.91,B=2.68,paint=0xff4716,mid=False,wing=False,
         zw=.13,za=-.20,zc=-.47,zb=-.80,zq=-.58,roof=1.27,sh=.90,g0=.77,g1=.57,ym=.55,
         nose=.40,lean=.10,roofmat='paint',
         D=[(-1,.90),(-.95,.965),(-.84,.985),(-.5,.99),(.13,.93),(.4,.85),(.72,.765),(.93,.68),(1,.60)],
         S=[(-1,.86),(-.88,.93),(-.64,.975),(-.3,.90),(.15,.86),(.58,.835),(.86,.75),(1,.60)],
         Y=[(-1,.34),(-.9,.19),(-.74,.125),(.78,.125),(.93,.16),(1,.25)],
         P=[(-1,.84),(-.92,.955),(-.64,1.0),(-.3,.945),(.2,.95),(.6,.99),(.88,.945),(1,.82)]),
    dict(id="strada",L=4.18,W=1.86,B=2.49,paint=0x1ac9e0,mid=False,wing=True,
         zw=.30,za=-.03,zc=-.44,zb=-.80,zq=-.60,roof=1.30,sh=.90,g0=.78,g1=.59,ym=.56,
         nose=.42,lean=.09,roofmat='carbon',
         D=[(-1,.94),(-.92,.99),(-.8,1.0),(-.5,1.0),(.30,.94),(.55,.865),(.82,.77),(.95,.70),(1,.64)],
         S=[(-1,.90),(-.86,.97),(-.62,.99),(-.25,.92),(.2,.88),(.58,.855),(.86,.77),(1,.64)],
         Y=[(-1,.36),(-.9,.2),(-.72,.13),(.75,.13),(.92,.17),(1,.26)],
         P=[(-1,.86),(-.9,.965),(-.62,1.0),(-.25,.95),(.2,.95),(.6,.99),(.88,.95),(1,.83)]),
    dict(id="solara",L=4.57,W=2.0,B=2.74,paint=0xf6bf28,mid=True,wing=False,
         zw=.42,za=.08,zc=-.17,zb=-.86,zq=-.30,roof=1.15,sh=.91,g0=.69,g1=.50,ym=.52,
         nose=.33,lean=.11,roofmat='paint',
         D=[(-1,.90),(-.93,.965),(-.82,.975),(-.5,.97),(.42,.79),(.6,.68),(.85,.58),(.96,.52),(1,.47)],
         S=[(-1,.86),(-.86,.95),(-.6,1.0),(-.3,.90),(.1,.78),(.6,.80),(.84,.70),(1,.49)],
         Y=[(-1,.33),(-.9,.17),(-.72,.11),(.76,.11),(.93,.14),(1,.22)],
         P=[(-1,.85),(-.9,.965),(-.6,1.0),(-.25,.93),(.15,.935),(.6,.985),(.88,.94),(1,.80)]),
    dict(id="vanta",L=4.75,W=2.04,B=2.82,paint=0xb197ff,mid=True,wing=True,
         zw=.46,za=.16,zc=-.12,zb=-.74,zq=-.26,roof=1.11,sh=.91,g0=.64,g1=.46,ym=.50,
         nose=.31,lean=.12,roofmat='carbon',
         D=[(-1,.88),(-.93,.95),(-.8,.96),(-.5,.94),(.46,.76),(.62,.65),(.86,.55),(.96,.49),(1,.44)],
         S=[(-1,.85),(-.85,.96),(-.6,1.01),(-.28,.88),(.1,.75),(.6,.79),(.85,.68),(1,.46)],
         Y=[(-1,.32),(-.9,.16),(-.72,.10),(.76,.10),(.93,.13),(1,.20)],
         P=[(-1,.84),(-.9,.965),(-.6,1.0),(-.25,.92),(.15,.93),(.6,.985),(.88,.935),(1,.79)]),
]
MATS = dict(
    rubber=(0x15171a,.77,0), glass=(0x101e2c,.105,.35), dark=(0x0a101a,.29,.3),
    carbon=(0x1e2329,.37,.48), alloy=(0xa5b2c1,.215,.88), chrome=(0xdfe7f9,.14,.93),
    rotor=(0x6a707b,.46,.74), ceramic=(0xf33a0c,.21,.25),
    led=(0xe0faff,.13,.16), stop=(0xfb1425,.17,.13), lens=(0x62061d,.22,.35),
    shadow=(0x030609,.77,.02), signal=(0xff9001,.21,.21))
pi = np.pi
sin,cos = np.sin,np.cos
def norm(x):
    return x/np.maximum(np.linalg.norm(x,axis=-1,keepdims=True),1e-10)
def curve(p):
    return PchipInterpolator(*zip(*p),extrapolate=True)

class Mesh:
    def __init__(self):
        self.parts={}
    def add(self,mat,points,faces,flip=False):
        p=np.array(points,dtype=float).reshape(-1,3)
        fs=np.array(faces,dtype=int).reshape(-1,3)
        if flip: fs=fs[:,::-1]
        a,b,c=p[fs].transpose(1,0,2)
        fn=np.cross(b-a,c-a)
        keep=np.linalg.norm(fn,axis=1)>1.e-10
        fs,fn=fs[keep],fn[keep]
        if not len(fs): return
        # Keep only referenced vertices so shared lofted grids stay compact.
        used=np.unique(fs)
        remap=np.full(len(p),-1)
        remap[used]=np.arange(len(used))
        p,fs=p[used],remap[fs]
        ns=np.zeros_like(p)
        fb=np.zeros_like(p)
        for ix in fs.T: np.add.at(ns,ix,norm(fn)); fb[ix]=norm(fn)
        # Where adjacent face normals cancel (folds, tube poles) the sum is ~0,
        # which shaders would normalise to NaN: use one adjacent face instead.
        weak=np.linalg.norm(ns,axis=1)<1e-4
        ns[weak]=fb[weak]
        pts,normals,tris=self.parts.setdefault(mat,([],[],[]))
        tris.extend((fs+len(pts)).tolist())
        pts.extend(p.tolist())
        normals.extend(norm(ns).tolist())
    def grid(self,mat,grid,flip=False,wrap=False):
        g=np.asarray(grid,float)
        rows,cols,_=g.shape
        faces=[]
        for a in range(rows-1):
            for b in range(cols if wrap else cols-1):
                i=a*cols+b
                j=a*cols+(b+1)%cols
                faces.extend([[i,i+cols,j],[j,i+cols,j+cols]])
        self.add(mat,g,faces,flip)
    def pipe(self,mat,points,radius,segments=6):
        p=np.asarray(points,float)
        tangent=norm(np.gradient(p,axis=0))
        axis=np.eye(3)[np.argmin(np.max(abs(tangent),axis=0))]
        u=norm(np.cross(tangent,axis))
        v=np.cross(tangent,u)
        a=np.arange(segments)*2*pi/segments
        ring=cos(a)[None,:,None]*u[:,None,:]+sin(a)[None,:,None]*v[:,None,:]
        self.grid(mat,p[:,None,:]+radius*ring,flip=True,wrap=True)
    def block(self,mat,pos,scale,angle=0,axis=0,roundness=.13):
        # Superellipsoids with soft specular edges. Each batch is a single mesh.
        def puff(v): return np.sign(v)*abs(v)**roundness
        v=np.linspace(-pi/2,pi/2,9)[:,None]
        u=np.arange(16)[None,:]*2*pi/16+.00001
        cy=np.where(np.abs(cos(v))<1e-6,0,cos(v))
        g=np.stack([puff(cy*cos(u)),puff(sin(v)+np.zeros_like(u)),puff(cy*sin(u))],axis=-1)*scale*.5
        i,j=(axis+1)%3,(axis+2)%3
        a,b=g[:,:,i].copy(),g[:,:,j].copy()
        g[:,:,i]=cos(angle)*a-sin(angle)*b
        g[:,:,j]=sin(angle)*a+cos(angle)*b
        self.grid(mat,g+pos,wrap=True)
    def save_glb(self,name):
        # Binary glTF 2.0: one node and mesh per material so the browser can
        # repaint 'paint' and find 'stop' for the brake lights by name.
        blob=bytearray(); views=[]; accessors=[]; meshes=[]; materials=[]
        def push(arr,target,comp,kind,bounds=False):
            while len(blob)%4: blob.append(0)
            data=arr.tobytes()
            views.append(dict(buffer=0,byteOffset=len(blob),byteLength=len(data),target=target))
            blob.extend(data)
            acc=dict(bufferView=len(views)-1,componentType=comp,count=len(arr),type=kind)
            if bounds: acc['min']=arr.min(0).tolist(); acc['max']=arr.max(0).tolist()
            accessors.append(acc)
            return len(accessors)-1
        total=0
        for mat,(pts,ns,tri) in self.parts.items():
            total+=len(tri)
            p=push(np.asarray(pts,dtype='<f4'),34962,5126,'VEC3',True)
            n=push(np.asarray(ns,dtype='<f4'),34962,5126,'VEC3')
            i=push(np.asarray(tri,dtype='<u4').ravel(),34963,5125,'SCALAR')
            rgb,r,metal=MATS[mat]
            col=[((rgb>>k&255)/255)**2.2 for k in (16,8,0)]
            m=dict(name=mat,doubleSided=True,pbrMetallicRoughness=dict(
                baseColorFactor=col+[1.0],metallicFactor=float(metal),roughnessFactor=float(r)))
            if mat in ['led','stop','signal']: m['emissiveFactor']=[min(1.0,c*1.8) for c in col]
            materials.append(m)
            meshes.append(dict(name=mat,primitives=[dict(attributes=dict(POSITION=p,NORMAL=n),indices=i,material=len(materials)-1)]))
        nodes=[dict(name=name,children=list(range(1,len(meshes)+1)))]
        nodes+=[dict(name=mesh['name'],mesh=k) for k,mesh in enumerate(meshes)]
        while len(blob)%4: blob.append(0)
        doc=dict(asset=dict(version='2.0',generator='Apex Ridge bodyshop'),scene=0,scenes=[dict(nodes=[0])],
                 nodes=nodes,meshes=meshes,materials=materials,accessors=accessors,bufferViews=views,
                 buffers=[dict(byteLength=len(blob))])
        text=json.dumps(doc,separators=(',',':')).encode()
        text+=b' '*((4-len(text)%4)%4)
        out=Path('web/assets/cars')
        out.mkdir(parents=True,exist_ok=True)
        file=out/(name+'.glb')
        with open(file,'wb') as f:
            f.write(struct.pack('<III',0x46546C67,2,12+8+len(text)+8+len(blob)))
            f.write(struct.pack('<II',len(text),0x4E4F534A)); f.write(text)
            f.write(struct.pack('<II',len(blob),0x004E4942)); f.write(bytes(blob))
        print(file,total,'triangles',file.stat().st_size,'bytes',flush=True)
    def save(self,name):
        if GLB: return self.save_glb(name)
        with tempfile.TemporaryDirectory() as folder:
            src=Path(folder)/(name+'.usdc')
            stage=Usd.Stage.CreateNew(str(src))
            UsdGeom.SetStageUpAxis(stage,UsdGeom.Tokens.y)
            UsdGeom.SetStageMetersPerUnit(stage,1)
            root=UsdGeom.Xform.Define(stage,'/Apex')
            stage.SetDefaultPrim(root.GetPrim())
            total=0
            for mat,(pts,ns,tri) in self.parts.items():
                total+=len(tri)
                mesh=UsdGeom.Mesh.Define(stage,'/Apex/'+mat)
                mesh.CreateSubdivisionSchemeAttr('none')
                mesh.CreateDoubleSidedAttr(True)
                xyz=np.asarray(pts,dtype='f')
                assert np.isfinite(xyz).all() and np.isfinite(ns).all()
                mesh.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(xyz))
                mesh.CreateExtentAttr(UsdGeom.PointBased.ComputeExtent(mesh.GetPointsAttr().Get()))
                mesh.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(np.asarray(ns,dtype='f')))
                mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
                mesh.CreateFaceVertexCountsAttr([3]*len(tri))
                mesh.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(np.asarray(tri,dtype='i').ravel()))
                m=UsdShade.Material.Define(stage,'/Apex/Materials/'+mat)
                shader=UsdShade.Shader.Define(stage,m.GetPath().AppendChild("Surface"))
                shader.CreateIdAttr('UsdPreviewSurface')
                rgb,r,metal=MATS[mat]
                col=Gf.Vec3f(*[((rgb>>i&255)/255)**2.2 for i in (16,8,0)])
                shader.CreateInput('diffuseColor',Sdf.ValueTypeNames.Color3f).Set(col)
                shader.CreateInput('roughness',Sdf.ValueTypeNames.Float).Set(r)
                shader.CreateInput('metallic',Sdf.ValueTypeNames.Float).Set(metal)
                if mat in ['led','stop','signal']:
                    shader.CreateInput('emissiveColor',Sdf.ValueTypeNames.Color3f).Set(col*1.8)
                shader.CreateOutput('surface',Sdf.ValueTypeNames.Token)
                m.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(),'surface')
                UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim()).Bind(m)
            stage.GetRootLayer().Save()
            file='Assets/'+name+'.usdz'
            assert UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(str(src)),file)
            loaded = Usd.Stage.Open(file)
            assert loaded.GetDefaultPrim().IsValid()
            print(file, total,'triangles',Path(file).stat().st_size,'bytes',flush=True)

def patch(m,P,matfn,centre=(0,-.05,0)):
    """Add a (rows, cols, 3) grid, choosing a material per quad and orienting
    faces away from the body centre (majority vote per material group)."""
    P=np.asarray(P,float)
    rows,cols,_=P.shape
    flat=P.reshape(-1,3)
    groups={}
    for a in range(rows-1):
        for b in range(cols-1):
            mat=matfn(a,b)
            if mat is None: continue
            i=a*cols+b; j=i+1
            groups.setdefault(mat,[]).extend([[i,i+cols,j],[j,i+cols,j+cols]])
    c=np.array(centre)
    for mat,f in groups.items():
        f=np.array(f)
        a,b,d=flat[f].transpose(1,0,2)
        n=np.cross(b-a,d-a)
        vote=np.sum(np.einsum('ij,ij->i',n,(a+b+d)/3-c))
        m.add(mat,flat,f,flip=vote<0)

class Body:
    """One continuous lofted skin. A cross-section at station z runs from the
    bottom centre (u=0) out under the rocker, up the side, over the shoulder,
    across the deck, up the side glass and over the roof to the top centre (u=6).
    Bands: 0 floor, 1 rocker, 2 upper side, 3 deck, 4 side glass, 5 roof."""
    def __init__(s,d):
        s.d=d
        s.l,s.hw,s.ax=d['L']/2,d['W']/2,d['B']/2
        f=lambda pts:curve([(a*s.l,h+GROUND) for a,h in pts])
        s.D,s.S,s.Y=f(d['D']),f(d['S']),f(d['Y'])
        s.P=curve([(a*s.l,r*s.hw) for a,r in d['P']])
        s.zw,s.za,s.zc,s.zb,s.zq=[d[k]*s.l for k in ('zw','za','zc','zb','zq')]
        roof=d['roof']+GROUND
        s.C=curve([(s.zb,float(s.D(s.zb))),(s.zc,roof-.018),((s.zc+s.za)/2,roof),
                   (s.za,roof-.024),(s.zw,float(s.D(s.zw)))])
    def sec(s,z):
        z=float(np.clip(z,-s.l,s.l))
        D,S,Y,xm=float(s.D(z)),float(s.S(z)),float(s.Y(z)),float(s.P(z))
        gh=max(0.,float(s.C(z))-D) if s.zb<z<s.zw else 0.
        xsh=s.d['sh']*xm
        taper=1-.12*float(np.clip((s.zc-z)/(s.zc-s.zb),0,1))-.04*float(np.clip((z-s.za)/(s.zw-s.za),0,1))
        g0=min(s.d['g0']*s.hw*taper,xsh-.06)
        g1=min(s.d['g1']*s.hw*taper,g0-.06)
        ym=min(max(s.d['ym']+GROUND,Y+.09),S-.14)
        return dict(D=D,S=S,Y=Y,xm=xm,xsh=xsh,g0=g0,g1=g1,gh=gh,ym=ym,xr=xm-.08)
    def raw(s,z,u,q):
        band=min(int(u),5); t=u-band
        th=t*pi/2
        deck=lambda x:q['S']+(q['D']-q['S'])*(1-(x/q['xsh'])**2)
        clamp=False
        if band==0:
            x,y=q['xr']*t,q['Y']
        elif band==1:
            p=2/2.8
            x=q['xr']+(q['xm']-q['xr'])*sin(th)**p
            y=q['ym']-(q['ym']-q['Y'])*cos(th)**p
        elif band==2:
            p=2/2.5
            x=q['xsh']+(q['xm']-q['xsh'])*cos(th)**p
            y=q['ym']+(q['S']-q['ym'])*sin(th)**p
        elif band==3:
            x=q['xsh']+(q['g0']-q['xsh'])*t; y=deck(x)
        elif band==4:
            x=q['g0']+(q['g1']-q['g0'])*t; y=deck(x)+q['gh']*(t+.16*t*(1-t))
        else:
            x=q['g1']*(1-t); y=deck(x)+q['gh']
        # Arch cut only over the tyre; the floor and a low bonnet stay intact.
        if band<=2 and x>s.hw-.135-.17:
            for a in (s.ax,-s.ax):
                dz=z-a
                if abs(dz)<ARCH:
                    ya=WHEEL_Y+math.sqrt(ARCH*ARCH-dz*dz)
                    if y<ya: y,clamp=ya,True
        return x,y,clamp
    def lean(s,sign,x,y):
        if sign>0: yn,a=s.d['nose']+GROUND,s.d['lean']
        else: yn,a=float(s.Y(-s.l))+GROUND*0+.22,.06
        return a*min(1.,((y-yn)/.42)**2)+.15*(x/s.hw)**4
    def shape(s,x,y,z):
        E=.55
        for sign in (1,-1):
            k=(sign*z-(s.l-E))/E
            if k>0:
                k=min(k,1.)
                x*=1-.07*k*k
                z-=sign*k*k*s.lean(sign,x,y)
        return x,y,z
    def at(s,z,u,side=1):
        x,y,_=s.raw(z,u,s.sec(z))
        x,y,z=s.shape(x,y,z)
        return np.array([side*x,y,z])
    def normal(s,z,u,side=1):
        a=s.at(z+.01,u,side)-s.at(z-.01,u,side)
        b=s.at(z,min(u+.01,6),side)-s.at(z,max(u-.01,0),side)
        n=norm(np.cross(a,b))
        return n if np.dot(n,s.at(z,u,side)-[0,-.05,0])>0 else -n
    def cap_at(s,sign,u,t,side=1):
        z=sign*s.l
        x,y,_=s.raw(z,u,s.sec(z))
        x,y,z=s.shape(x*(1-t),y,z)
        return np.array([side*x,y,z])

US=np.concatenate([b+np.linspace(0,1,n)[:-1] for b,n in ((0,4),(1,9),(2,10),(3,7),(4,7),(5,8))]+[[6.]])

def sculpt(d):
    MATS['paint']=(d['paint'],.2,.5)
    m=Mesh()
    b=Body(d)
    l,ax,hw=b.l,b.ax,b.hw
    zs=np.concatenate([np.linspace(-l,l,110),
        *[a+ARCH*sin(np.linspace(-pi/2,pi/2,25)) for a in (-ax,ax)],
        l-.55*np.linspace(0,1,14)**2,-l+.55*np.linspace(0,1,14)**2,
        [b.zw,b.za,b.zc,b.zb,b.zq]])
    zs=np.unique(np.round(np.clip(zs,-l,l),5))
    secs=[b.sec(z) for z in zs]
    for side in (1,-1):
        P=np.zeros((len(zs),len(US),3)); Cl=np.zeros((len(zs),len(US)),bool)
        for i,z in enumerate(zs):
            for j,u in enumerate(US):
                x,y,c=b.raw(z,u,secs[i])
                x,y,z2=b.shape(x,y,z)
                P[i,j]=[side*x,y,z2]; Cl[i,j]=c
        def mat(i,j):
            if Cl[i,j] and Cl[i+1,j] and Cl[i,j+1] and Cl[i+1,j+1]: return 'shadow'
            band=int(US[j]); z=(zs[i]+zs[i+1])/2
            gh=min(secs[i]['gh'],secs[i+1]['gh'])
            if band==0: return 'shadow'
            if band==4: return 'glass' if (b.zq<z<b.zw and gh>.05) else 'paint'
            if band==5:
                if gh>.012 and (z>b.za or z<b.zc): return 'glass'
                return d['roofmat'] if gh>.012 else 'paint'
            return 'paint'
        patch(m,P,mat)
        for sign in (1,-1):
            cap=[[b.cap_at(sign,u,t,side) for t in np.linspace(0,1,8)] for u in US]
            patch(m,cap,lambda i,j:'shadow' if US[i]<1 else 'paint')

    def decal(mat,z0,z1,ur,side,off=.004,nz=14,nu=6):
        g=[]
        for t in np.linspace(0,1,nz):
            z=z0+(z1-z0)*t
            u0,u1=ur(t)
            g.append([b.at(z,u,side)+b.normal(z,u,side)*off for u in np.linspace(u0,u1,nu)])
        patch(m,g,lambda i,j:mat)
        return g
    def capdecal(mat,sign,u0,u1,t0,t1,side,off=.005,nu=8,nt=8):
        g=[[b.cap_at(sign,u,t,side)+[0,0,sign*off] for t in np.linspace(t0,t1,nt)] for u in np.linspace(u0,u1,nu)]
        patch(m,g,lambda i,j:mat)
    def line(mat,pts,r):
        m.pipe(mat,np.array(pts),r,segments=6)

    mid=d['mid']
    for side in (1,-1):
        # Headlights wrap the front corner: a swept lens over the wing that
        # continues across the top of the fascia, with an LED signature line.
        z0,z1=l-(.50 if mid else .40),l
        lo,hi=(2.62,3.62) if mid else (2.42,3.55)
        lu=lambda t:(lo+.45*(1-t)**2,hi-.12*(1-t))
        decal('dark',z0,z1,lu,side,off=.005)
        capdecal('dark',1,lo,hi,0,.30 if mid else .34,side,off=.005,nu=8,nt=6)
        sig=[b.at(z0+(z1-z0)*t,lu(t)[0]+.12,side)+b.normal(z0+(z1-z0)*t,lu(t)[0]+.12,side)*.010 for t in np.linspace(.1,1,10)]
        sig+=[b.cap_at(1,lo+.12,t,side)+[0,0,.011] for t in np.linspace(.02,.30 if mid else .34,6)]
        line('led',sig,.009)
        for t in (.10,.22):
            c=b.cap_at(1,(lo+hi)/2+.12,t,side)+[0,0,.012]
            m.block('chrome',c,[.075,.055,.02],roundness=.9)
            m.block('led',c+[0,0,.008],[.045,.035,.008],roundness=.9)
        if not mid:
            # Upper grille between the lamps on the front-engined cars.
            capdecal('shadow',1,2.05,2.5,.42,1,side,off=.005,nu=4,nt=8)
        # Lower intakes on the nose and the carbon splitter.
        capdecal('shadow',1,.55,1.75,.08,.62 if mid else .5,side)
        capdecal('shadow',1,.35,.9,.62 if mid else .5,1,side)
        # Tail light bar across the rear face and onto the deck edge.
        capdecal('stop',-1,2.62,2.95,0,.97,side,off=.006,nu=4,nt=14)
        decal('stop',-l+.003,-l+.10,lambda t:(2.62,2.98),side,off=.006,nz=4,nu=4)
        capdecal('shadow',-1,.45,1.45,.12,1,side)
        # Door shut lines, handle and sill.
        zf=ax-ARCH-.10; zr=zf-(1.05 if mid else 1.18)
        for z in (zf,zr):
            line('dark',[b.at(z,u,side)+b.normal(z,u,side)*.0015 for u in np.linspace(1.35,4.0,14)],.0035)
        line('dark',[b.at(z,1.35,side)+b.normal(z,1.35,side)*.0015 for z in np.linspace(zr,zf,12)],.0035)
        hz=zr+.18; hp=b.at(hz,2.78,side)+b.normal(hz,2.78,side)*.006
        m.block('dark',hp,[.016,.022,.15],roundness=.6)
        decal('carbon',-ax+ARCH+.06,ax-ARCH-.06,lambda t:(1.02,1.42),side,off=.005,nz=6,nu=4)
        # Window trim: belt, roof rail / A-pillar and the rear edge of the glass.
        line('dark',[b.at(z,4.0,side)+b.normal(z,4.0,side)*.004 for z in np.linspace(b.zq,b.zw-.02,24)],.007)
        zr_=np.linspace(b.zb+.02,b.zw-.01,40)
        line('paint' if d['roofmat']=='paint' else 'carbon',[b.at(z,5.0,side)+b.normal(z,5.0,side)*.006 for z in zr_],.022)
        line('dark',[b.at(b.zq,u,side)+b.normal(b.zq,u,side)*.004 for u in np.linspace(4.0,5.0,8)],.01)
        # Mirror on a short stalk at the base of the A-pillar.
        mz=b.zw-.20
        base=b.at(mz,4.05,side)
        head=base+[side*.17,.085,0]
        line('dark',[base,base+[side*.08,.05,0],head],.015)
        m.block('paint',head+[side*.02,0,0],[.15,.085,.11],roundness=.45)
        m.block('chrome',head+[side*.02,0,-.058],[.12,.065,.01],roundness=.4)
        if mid:
            # Side intake ahead of the rear wheel feeding the engine.
            decal('shadow',-ax+ARCH+.05,-ax+ARCH+.62,lambda t:(2.05+.25*(1-t),2.85),side,off=.004,nz=10,nu=6)
            for j in range(4):
                u=2.25+.15*j
                line('carbon',[b.at(z,u,side)+b.normal(z,u,side)*.008 for z in np.linspace(-ax+ARCH+.1,-ax+ARCH+.55,6)],.006)
        else:
            # Front fender vent behind the wheel arch.
            decal('dark',ax-ARCH-.24,ax-ARCH-.06,lambda t:(2.35,2.62),side,off=.004,nz=5,nu=4)
    # Grille bars across the lower intake.
    for y in (.25,.31,.37):
        yy=y+GROUND
        pts=[]
        for x in np.linspace(-hw*.6,hw*.6,13):
            zf_=l-b.lean(1,abs(x),yy)*1.0-.005
            pts.append([x,yy,zf_])
        line('carbon',pts,.006)
    # Splitter, diffuser, exhausts.
    yb=float(b.Y(l))+.0
    m.block('carbon',[0,float(b.Y(l*.97))-.015,l-.08],[hw*1.85,.025,.32],roundness=.35)
    ry=float(b.Y(-l*.97))
    m.block('carbon',[0,ry+.02,-l+.25],[hw*1.4,.05,.5],roundness=.4)
    for k in range(-3,4):
        m.block('carbon',[k*.17,ry-.02,-l+.2],[.012,.1,.42],roundness=.5)
    pipes=[-.14,.14] if mid else [-.62,-.48,.48,.62]
    for x in pipes:
        a=np.linspace(0,2*pi,25)
        ey=ry+.10
        c=[[x+.045*cos(t),ey+.045*sin(t),-l-.01] for t in a]
        z_back=float(b.cap_at(-1,1.2,0)[2])
        line('chrome',[[p[0],p[1],z_back-.02] for p in c],.009)
        m.block('shadow',[x,ey,z_back-.015],[.08,.08,.02],roundness=.95)
    if d['wing']:
        # Rear wing: cambered blade, endplates and two swan-neck stands.
        chord,span=.34,d['W']*.86
        wz=-l+.30; wy=float(b.D(-l+.3))+.30
        prof=[]
        for t in np.linspace(0,2*pi,24,endpoint=False):
            zz=-chord/2*cos(t); yy=.022*sin(t)+.03*(1-(2*zz/chord)**2)
            prof.append((zz,yy))
        grid=[[[x,wy+yy+.06*zz,wz+zz] for zz,yy in prof] for x in np.linspace(-span/2,span/2,12)]
        m.grid('carbon',grid,wrap=True)
        for s_ in (-1,1):
            m.block('carbon',[s_*span/2,wy-.02,wz],[.014,.2,chord*1.15],roundness=.5)
            line('carbon',[b.at(wz+.15,3.6,s_)+[0,-.01,0],[s_*hw*.42,wy-.08,wz+.1],[s_*hw*.42,wy,wz]],.016)
    m.save('Body_'+d['id'])


def wheel():
    m=Mesh()
    def lathe(mat,profile,n=56):
        u=np.arange(n)*2*pi/n
        m.grid(mat,[np.array([u*0+x,r*cos(u),r*sin(u)]).T for x,r in profile],flip=True,wrap=True)
    lathe('rubber',[(-.129,.217),(-.13,.301),(-.124,.328),(-.113,.34),(-.099,.345),(.099,.345),(.113,.34),(.124,.328),(.13,.301),(.129,.217)])
    for side in (-1,1):
        def face(mat,pr,n=48):
            lathe(mat,[(x*side,r)for x,r in (pr if side==1 else pr[::-1])],n)
        face('chrome',[(.117,.253),(.13,.251),(.133,.239),(.12,.231)])
        face('rubber',[(.128,.306),(.132,.304),(.132,.296),(.128,.294)])
        face('rotor',[(.056,.198),(.082,.198),(.083,.027)])
        face('carbon',[(.094,.074),(.129,.067),(.131,.039)],24)
        face('alloy',[(.129,.039),(.134,.037),(.134,.002)],18)
        for i in range(5):
            a=i*2*pi/5
            for b in (-1,1):
                pr=[]
                for t in np.linspace(0,1,7):
                    r=.049+.195*t
                    w=.013-.004*t
                    th=a+b*t*.24
                    pr.append([[side*x,r*cos(th)-offset*sin(th),r*sin(th)+offset*cos(th)]for x,offset in [(.129,w),(.127,-w),(.091,-w),(.091,w)]])
                m.grid('alloy',pr,flip=side<0,wrap=True)
            facepoints=[[.133*side,.052*cos(a),.052*sin(a)],[.138*side,.052*cos(a),.052*sin(a)]]
            m.pipe("chrome",facepoints,.008)
        for a in np.arange(20)*pi/10:
            for r in (.153,.172):
                pts=[[.085*side,r*cos(a)+.004*cos(t),r*sin(a)+.004*sin(t)] for t in np.arange(6)*pi/3]
                m.add('shadow',pts,[[0,i,i+1] for i in range(1,5)],flip=side<0)
    lathe('dark',[(-.118,.234),(.118,.234)],44)
    m.save('Wheel')
if __name__=='__main__':
    only=[a for a in sys.argv[1:] if not a.startswith('--')]
    for c in CARS:
        if not only or c['id'] in only: sculpt(c)
    if not only: wheel()
