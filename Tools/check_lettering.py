"""Compare the shipped 2x luminance heads on held-out monochrome lettering."""
import sys, re
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageFilter
import numpy as np

def weights(path):
    arrays=re.findall(r'\{([^}]+)\}',Path(path).read_text())
    w,b,v,c=[np.fromstring(a.replace("f",""),dtype="f",sep=",") for a in arrays]
    return w.reshape(25,32),b,v.reshape(8,32).T,c

def lettering(font,size,blur):
    image=Image.new("L",(size*18,2*size),255)
    draw=ImageDraw.Draw(image)
    draw.text((5,3),"警察請聽清楚當時風聲穿過樹縫？！",font=ImageFont.truetype(font,size),fill=12)
    draw.line((4,size+7,size*17,size*2-3),fill=0,width=2)
    truth=np.asarray(image,dtype='f')/255
    low=image.resize((image.width//2,image.height//2),Image.Resampling.BOX)
    if blur: low=low.filter(ImageFilter.GaussianBlur(blur))
    a=np.asarray(low,dtype='f')/255
    s=np.lib.stride_tricks.sliding_window_view(np.pad(a,2,mode="edge"),(5,5)).reshape(-1,25)
    t=truth.reshape(a.shape[0],2,a.shape[1],2).transpose(0,2,1,3).reshape(-1,4)
    return s,t

def measure(paths):
    for blur in (0,.45,.65,.85):
        pairs=[lettering("simhei.ttf",size,blur) for size in (24,36,50,64)]
        s,t=[np.concatenate(items) for items in zip(*pairs)]
        mid=s[:,12,None]
        diff=mid-s[:,[7,11,13,17]].mean(axis=1,keepdims=True)
        print("Blur",blur," 2x pixel RMSE / mean absolute error after 2x reduction / stroke contrast")
        for path in paths:
            w,b,v,c=weights(path)
            y=np.maximum((s-mid)*2@w+b,0)@v+c
            for gain in (0,.28):
                extra=np.clip(gain*diff*np.clip((abs(diff)-.015)*24,0,1),-14/255,14/255)
                pred=np.rint(255*np.clip(mid+np.clip(y[:,:4],-.55,.55)+extra,0,1))/255
                small=pred.mean(1)
                target=t.mean(1)
                print(path,gain,round(float(np.mean((pred-t)**2)**.5),5),round(float(abs(small-target).mean()),5),round(float(np.std(small)/np.std(target)),4))

if __name__=="__main__":
    measure(sys.argv[1:] or ["App/InkWeights.h"])
