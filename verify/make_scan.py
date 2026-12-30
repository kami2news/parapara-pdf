# 重いスキャンの本のまね（200 ページ・約 240 MB）
import io,os,random,img2pdf
from PIL import Image,ImageDraw
out=[]
for n in range(200):
    im=Image.frombytes('L',(1240,1754),os.urandom(1240*1754)).point(lambda v:225+v//9).convert('RGB')
    d=ImageDraw.Draw(im)
    for y in range(120,1650,34):
        x=110
        while x<1100:
            w=random.randint(12,40); d.rectangle((x,y,x+w,y+16),fill=(40,40,40)); x+=w+8
    d.rectangle((500,820,740,920),fill='white'); d.text((560,840),str(n+1),fill='black',font_size=64)
    b=io.BytesIO(); im.save(b,'JPEG',quality=96); out.append(b.getvalue())
os.makedirs('www',exist_ok=True)
open('www/scan.pdf','wb').write(img2pdf.convert(out,layout_fun=img2pdf.get_fixed_dpi_layout_fun((150,150))))
print(os.path.getsize('www/scan.pdf')>>20,'MB')
