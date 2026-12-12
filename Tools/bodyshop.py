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

CARS = [
    # file, length, width, wheelbase, roof top, roof aft offset, paint
    ("velocita",4.45,1.91,2.68,.712,-.295,0xff4716),
    ("strada",4.18,1.86,2.49,.778,-.12,0x1ac9e0),
    ("solara",4.57,2.0,2.74,.601,.085,0xf6bf28),
    ("vanta",4.75,2.04,2.82,.542,.22,0xb197ff)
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
        ns=np.zeros_like(p)
        for ix in fs.T: np.add.at(ns,ix,norm(fn))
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

def coupe(index,spec):
    name,length,width,base,top,cab,rgb=spec
    MATS['paint']=(rgb,.195,.48)
    m=Mesh()
    l,w,ax=length/2,width/2,base/2
    exotic=index>=2
    rear=[.266,.315,.292,.303][index]
    nose=[.046,.087,.022,.003][index]
    # Belt line and plan outline through both wheel centres.
    belt=curve([(-1,rear),(-.89,rear+.025),(-.62,[.342,.371,.352,.38][index]),
                (-.15,.278),(.30,[.26,.317,.245,.225][index]),(.60,[.254,.29,.243,.239][index]),(.82,.185),(.96,nose+.048),(1,nose)])
    plan=curve([(-1,.87),(-.94,.968),(-.65,1),(-.2,.922 if exotic else .954),
                (.22,.941),(.61,.996),(.93,.948),(1,.80)])
    def cut(z):return max(0,1-min((abs(z+ax)/.43)**2,(abs(z-ax)/.43)**2))
    def bottom(z):
        d=min(abs(z-ax),abs(z+ax))
        if d>=.392:return -.395+.033*(z/l)**6
        return -.227+math.sqrt(max(0,.392**2-d*d))
    def hood(u,z):
        a=abs(u)
        wi=plan(z/l)*w
        flare=.042*math.exp(-((a-.805)/.171)**2)*min(1,.18+cut(z)*1.2)
        spine=(.024 if exotic else .042)*(1-a*a)
        return np.array([wi*u,float(belt(z/l))+flare+spine-.033*a**9,z])
    def flank(u,z):
        high=hood(1,z)
        low=bottom(z)
        lip=.009*np.exp(-((u-.075)/.08)**2)
        wi=high[0]*(1+.026*sin(pi*u)-.066*(1-u)**2) + lip
        return [wi,low+(high[1]-low)*u,z]
    zs=np.unique(np.round(np.concatenate([np.linspace(-l,l,81),
        *[s*ax+.392*sin(np.linspace(-pi/2,pi/2,35)) for s in (-1,1)],[-l+.025,l-.025]]),6))
    ulist=np.linspace(-1,1,35)
    m.grid('paint',[[hood(u,z) for u in ulist] for z in zs])
    def fascia(s,x,y,pad=0):
        # Rounded wrap at the nose and tail.
        return [x,y,s*(l+pad-.052*(x/w)**4-.012*((y+.08)*4)**2)]
    for s in [-1,1]:
        g=[]
        for z in zs:
            row=[flank(u,z) for u in [0,.04,.13,.26,.39,.53,.67,.79,.91,.976,1]]
            g.append(np.array(row)*[s,1,1])
        m.grid('paint',g,flip=s>0)
        for z0 in (-ax,ax):
            ring=np.linspace(-pi/2,pi/2,32)
            zz=z0+.392*sin(ring)
            edge=[flank(.01,z) for z in zz]
            edge=np.array(edge)*[s,1,1]
            m.pipe('carbon',edge,.011)
            m.grid('shadow',[[v,v-[s*.26,0,0]] for v in edge],flip=s<0)
        # Door shut lines, side intake blades, sill and a two-piece mirror.
        zsill=(base-.83)/2
        m.block('carbon',[s*w*.896,-.378,0],[.133,.078,2*zsill])
        m.pipe('paint',[[s*w*.951,-.38,-zsill],[s*w*.967,-.356,.13],[s*w*.957,-.355,zsill]],.014)
        z1,z2=-ax+.50,ax-.48
        seam=[(.97,z1+.06),(.62,z1),(.18,z1+.06),(.106,z1+.18),(.092,z2-.17),(.17,z2-.07),(.70,z2),(.97,z2-.11)]
        m.pipe('dark',[(np.array(flank(u,z))+[.003,0,0])*[s,1,1] for u,z in seam],.005)
        h=np.array(flank(.79,z1+.22))*[s,1,1]
        m.block('dark',h+[s*.008,0,0],[.025,.032,.162])
        m.pipe('dark',[[s*w*.79,.285,cab+.49],[s*(w+.025),.366,cab+.47]],.022)
        m.block('paint',[s*(w+.033),.39,cab+.455],[.212,.089,.149],roundness=.55)
        m.block('glass',[s*(w+.035),.389,cab+.391],[.17,.059,.024],roundness=.5)
        if exotic:
            profile=[(.8,z1+.12),(.78,z1+.54),(.17,z1+.18),(.10,z1+.045)]
            panel=[(np.array(flank(u,z))+[.03,0,0])*[s,1,1] for u,z in profile]
            m.add('shadow',panel,[[0,1,2],[2,3,0]],flip=s>0)
            m.pipe("carbon",panel+[panel[0]],.015)
        # Headlight islands are embedded in the curved hood and carry two blades.
        x0=.49 if not exotic else .56
        def lens(u,v):
            x=x0+(.90-x0)*u
            z=l-.052-.182*u-v*(.145 if not exotic else .102)
            return hood(s*x,z)+[0,.009,0]
        m.grid('dark',[[lens(u,v) for u in np.linspace(0,1,12)] for v in np.linspace(0,1,5)],flip=s<0)
        for t in [.20,.65]:
            m.pipe('led',[lens(u,t)+[0,.012,0] for u in np.linspace(.06,.94,11)],.010)
        m.pipe('signal',[lens(.97,v)+[0,.011,0] for v in [.12,.9]],.011)
        m.pipe('dark',[hood(s*u,z)+[0,.004,0] for u,z in [(.43,l-.058),(.52,l-.23),(.59,ax),(.67,cab+.97)]],.005)
        for i in range(3 if exotic else 2):
            z=ax+.09-i*.055
            m.pipe('carbon',[hood(s*u,z)+[0,.008,0] for u in np.linspace(.29,.49,7)],.016)
        # Front and tail surfaces share their border vertices with the top skin.
        face=[]
        for u in ulist:
            high=hood(u,s*l)
            face.append([np.array(fascia(s,high[0]*(.985+.032*sin(t*pi)),(1-t)*(-.365)+high[1]*t)) if t<1 else high for t in (0,.12,.3,.5,.78,.94,1)])
        m.grid('paint',face,flip=s<0)
        # Lip, recessed lower intake, fine grille strakes.
        m.block('carbon',[0,-.369,s*(l-.042)],[w*1.72,.053,.22])
        m.block('shadow',[0,-.215,s*(l+.001)],[w*1.46,.183,.052],roundness=.32)
        for i in range(-7,8):
            m.block('carbon',[w*i*.088,-.219,s*(l+.03)],[.013,.142,.018])
    if exotic:
        # Tapered side inlets, carbon centre nose and a vented engine deck.
        for side in [-1,1]:
            m.block('dark',[side*.574,-.185,l+.019],[.435,.232,.052],axis=2,angle=-side*.125,roundness=.31)
            for j in range(3):
                m.block('carbon',[side*.578,-.12-.052*j,l+.05],[.35,.016,.017],angle=.28)
            m.block('paint',[side*.341,-.19,l+.058],[.065,.296,.064],axis=2,angle=side*.24)
            for j in range(5):
                z=-l+.30+.102*j
                m.pipe('carbon',[hood(side*u,z)+[0,.017,0] for u in np.linspace(.10,.59,12)],.031)
            if index==3:
                for j in range(4):
                    m.block('carbon',[side*(.15+j*.106),-.328,-l-.032],[.025,.173,.243],angle=.22)
                m.pipe('dark',[hood(side*.209,z)+[0,.008,0] for z in np.linspace(l-.06,l-.909,14)],.011)
    else:
        if index==1:
            for s in [-1,1]:
                # Touring twin stripes, interrupted by windows.
                for a,b in [(1.02,l-.018),(-l+.12,-1.39)]:
                    m.grid('dark',[[hood(u*s,z)+[0,.006,0] for u in (.041,.126)] for z in np.linspace(a,b,20)],flip=s<0)
        for s in [-1,1]:
            m.block('carbon',[s*.637,-.11,l+.018],[.194,.077,.051],roundness=.46)
            m.block('led',[s*.635,-.11,l+.044],[.132,.015,.013])
    m.block('dark',[0,.099,-l],[w*1.76,.207,.066],roundness=.37)
    m.block('shadow',[0,-.407,0],[w*1.48,.015,l*1.94])
    for s in [-1,1]:
        for k in range(2):
            x=s*(.56+.139*k)
            m.block('alloy',[x,-.248,-l-.019],[.128,.102,.124],roundness=.92)
            m.block('shadow',[x,-.246,-l-.063],[.104,.079,.060],roundness=.95)
        if index==1:
            for q in [.407,.651]:
                m.block('lens',[s*q,.122,-l-.038],[.188,.150,.032],roundness=.98)
                a=np.linspace(0,2*pi,29)
                m.pipe("stop",np.array([s*q+.067*sin(a),.122+.051*cos(a),-.061-l+0*a]).T,.013)
        else:
            inner=[.14,.20,.32,.035][index]
            for i in range(2):
                m.pipe('stop',[[s*x,.146-.05*i+.034*(x/.79)**4,-l-.042] for x in np.linspace(inner+i*.135,.784,14)],.014)
        m.block('carbon',[s*.84,-.265,-l+.072],[.038,.22,.239])
        if index in (1,3):
            m.block('carbon',[s*.55,rear+.105,-l+.15],[.036,.29,.095],angle=.2)
            m.block('paint',[s*w*.981,rear+.256,-l+.09],[.044,.126,.303],angle=.14)
    if index in (1,3):m.block('carbon',[0,rear+.241,-l+.097],[w*1.96,.046,.27],angle=.12)
    else:m.block('carbon',[0,rear+.033,-l+.04],[w*1.56,.043,.119],angle=.24)
    # Coupe glasshouse. A continuous greenhouse is cut into three glass areas
    # by independent A, B and C pillars with a thin painted roof and inset seals.
    ra=[1.17,1.26,1.28,1.30][index]
    fr=[1.21,1.23,1.18,1.08][index]
    canopy=curve([(-ra,.34),(-.69,top-.111),(-.415,top-.032),(-.10,top),(.28,top-.019),(.495,top-.069),(fr,.238)])
    def glass(u,z):
        q=(z+ra)/(ra+fr)
        ww=w*(.662+.118*sin(pi*q))
        basey=.296-.096*q
        height=max(.025,canopy(z)-basey)
        x=ww*(u*.83+.17*u**7)
        y=basey+height*(1-.062*u*u-.938*u**12)
        return np.array([x,y,z+cab+.113*u*u*(1-2*q)])
    gzs=np.linspace(-ra,fr,44)
    m.grid('glass',[[glass(u,z) for u in np.linspace(-1,1,43)] for z in gzs])
    m.grid('paint' if index in (0,1) else 'carbon',[[glass(u,z)+[0,.012,0] for u in np.linspace(-.819,.819,25)] for z in np.linspace(-.47,.422,21)])
    for s in [-1,1]:
        for z0,z1,spread in [(-.43,-ra+.13,.093),(.374,fr-.115,.026)]:
            pts=[]
            for t in np.linspace(0,1,18):
                z=z0+(z1-z0)*t
                pts.append([glass(s*(.797+.196*t),z+offset)+[s*.006,.012,0] for offset in np.linspace(-spread,spread,5)])
            m.grid('paint',pts,flip=s>0)
        m.pipe('dark',[glass(s*u,-.238)+[s*.008,.004,0] for u in np.linspace(.835,1,14)],.022)
        m.pipe('paint',[glass(s*.823,z)+[s*.002,.015,0] for z in np.linspace(-.48,.445,20)],.018)
    m.save('Body_'+name)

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
    for i,c in enumerate(CARS):coupe(i,c)
    wheel()
