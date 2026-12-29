package studio.luma.film

import android.content.Context
import android.graphics.*
import android.view.*
import kotlin.math.*

val proNames=buildMap<Int,String>{
    fun series(start:Int,text:String)=text.split(' ').forEachIndexed{i,name->put(i+start,name)}
    series(77,"配置 高光恢复 色温K 偏色 线性曝光 明度降噪 色彩降噪 保留细节 锐化半径 边缘保护 颗粒大小 粗糙度 彩色颗粒 中点 圆度 羽化 中心横移 中心纵移 保护高光 混合 平衡 畸变 去紫边 失光修正 色彩空间 目标色相 色相范围 最低饱和 最高饱和 最低明度 最高明度 色相 饱和度 明度 范围预览 红校准 绿校准 蓝校准 红色差 蓝色差")
    put(FACE_SKIN,"面部磨皮")
    put(SMALL_HEAD,"小头")
    put(BODY_SKIN,"身体磨皮")
    series(127,"磨皮模式 均匀肤色 智能祛痘 淡化皱纹 减油光 去红 去黄 透亮美白 皮肤纹理 脸颈统一 法令纹 颈纹 保留痣斑 小脸 脸宽 脸长 颧骨 太阳穴 额头高度 下巴宽度 双下巴 发际线 鼻翼 鼻梁宽 鼻头大小 鼻长 鼻尖位置 鼻梁立体 嘴巴大小 唇厚 上唇 下唇 嘴角 人中 唇位 牙齿去黄 面部对称")
    series(164,"眼宽 眼高 开眼角 眼尾角度 上眼睑 下眼睑 大小眼 眼神清晰 眼白去红 瞳孔大小 黑眼圈 眼袋 卧蚕 睫毛 反光横移 反光纵移 反光大小 反光柔和 左眼强度 右眼强度 光型 光照强度 光源横移 光源纵移 光源范围 光源色温 柔光 阴影 发量 碎发整理 蓬松 发色 光泽 白发淡化 发丝轮廓 唇色 唇彩 唇色调 腮红 眉色 眼影 鼻影 修容 面部高光")
    series(208,"颈长 颈宽 肩宽 肩斜 斜方肌 高低肩 上臂 前臂 背部 体态 躯干 腰线 收腹 胯宽 臀线 脚踝 腿长 腿型 膝位 左胳膊 右胳膊 左大腿 右大腿 左小腿 右小腿 背景保护 增高起点 增高终点 眉色调 腮红色调 影响宽度 眼影色调")
}
fun bilateral(key:Int)=when(key){
    in 0..76->key !in listOf(8,9,10,11,12,13,14,15,21,57,59,64,66,67,68,69,70)
    in 79..81,in 90..94,in 96..98,100,in 108..110,in 112..116,
    135,in 141..146,in 148..153,in 155..161,in 164..170,173,in 178..180,
    in 182..183,in 186..189,191,195,201,in 208..211,213,in 217..219,
    in 221..222,in 224..232,in 236..239->true
    else->false
}
fun proIcon(i:Int)=when(i){
    in 79..80,189->R.drawable.ic_thermometer
    in 82..89->R.drawable.ic_focus
    in 90..95,98,99,100,115,116->R.drawable.ic_aperture
    in 102..114,195,in 199..207,236,237,239->R.drawable.ic_palette
    in 127..139->R.drawable.ic_droplet
    SMALL_HEAD->R.drawable.ic_small_head
    BODY_SKIN->R.drawable.ic_person_standing
    in 140..163->R.drawable.ic_scan_face
    in 164..183->R.drawable.ic_scan_eye
    in 184..191,78,81->R.drawable.ic_sun
    in 192..198->R.drawable.ic_sparkles
    214,215,227,228->R.drawable.ic_biceps_flexed
    in 223..232->R.drawable.ic_footprints
    in 208..238->R.drawable.ic_person_standing
    else->R.drawable.ic_sliders_horizontal
}

class Distribution(b:Bitmap,shadows:Boolean,lights:Boolean){
    val bins=Array(4){IntArray(256)}
    val clipping:Bitmap?
    init{
        val w=min(480,b.width)
        val h=max(1,min(640,b.height*w/b.width))
        val small=Bitmap.createScaledBitmap(b,w,h,false)
        val pixels=IntArray(w*h)
        small.getPixels(pixels,0,w,0,0,w,h)
        if(small!==b)small.recycle()
        for(i in pixels.indices){
            val p=pixels[i]
            val r=Color.red(p);val g=Color.green(p);val v=Color.blue(p)
            bins[0][(54*r+183*g+19*v)/256]++
            bins[1][r]++;bins[2][g]++;bins[3][v]++
            val lo=minOf(r,g,v);val hi=maxOf(r,g,v)
            pixels[i]=when{
                lights && lo>=254->0xcaff3333.toInt()
                shadows && hi<=1->0xca1659ff.toInt()
                lights && hi>=254->0x89ff9b22.toInt()
                shadows && lo<=1->0x8932cbff.toInt()
                else->0
            }
        }
        clipping=if(shadows||lights)Bitmap.createBitmap(pixels,w,h,Bitmap.Config.ARGB_8888) else null
    }
    fun bars(c:Canvas,r:RectF,ch:Int,color:Int){
        val values=bins[ch]
        val scale=r.height()/sqrt(max(1,values.max()).toFloat())
        val p=Paint().apply{this.color=color;strokeWidth=r.width()/256+1f}
        for(i in values.indices)if(values[i]>0){
            val x=r.left+(i+.5f)*r.width()/256f
            c.drawLine(x,r.bottom,x,r.bottom-scale*sqrt(values[i].toFloat()),p)
        }
    }
}

class ColorWheel(context:Context,var hue:Int,var strength:Int,private val change:(Int,Int,Boolean)->Unit):View(context){
    private val pen=Paint(Paint.ANTI_ALIAS_FLAG)
    private val d=resources.displayMetrics.density
    override fun onDraw(c:Canvas){
        val x=width*.5f;val y=height*.5f;val r=min(x,y)-8*d
        if(r<=0)return
        pen.style=Paint.Style.FILL
        pen.shader=SweepGradient(x,y,IntArray(13){Color.HSVToColor(floatArrayOf(it*30f,1f,1f))},null)
        c.drawCircle(x,y,r,pen)
        pen.shader=RadialGradient(x,y,r,Color.WHITE,0x00ffffff,Shader.TileMode.CLAMP)
        c.drawCircle(x,y,r,pen);pen.shader=null
        val a=hue*.06283185f
        val px=x+cos(a)*strength*r/100;val py=y+sin(a)*strength*r/100
        pen.style=Paint.Style.STROKE;pen.strokeWidth=d*3;pen.color=Color.BLACK
        c.drawCircle(px,py,6*d,pen);pen.strokeWidth=1.6f*d;pen.color=Color.WHITE;c.drawCircle(px,py,6*d,pen)
    }
    override fun onTouchEvent(e:MotionEvent):Boolean{
        val x=e.x-width*.5f;val y=e.y-height*.5f
        val r=max(1f,min(width,height)*.5f-8*d)
        hue=((atan2(y,x)*50/PI+100).roundToInt()%100)
        strength=(100*hypot(x,y)/r).roundToInt().coerceIn(0,100)
        change(hue,strength,e.actionMasked==MotionEvent.ACTION_UP || e.actionMasked==MotionEvent.ACTION_CANCEL)
        invalidate()
        return true
    }
}

class Scope(ctx:Context,val photo:Picture):View(ctx){
    var graph:Distribution?=null
    var histogram=false
    var low=false;var high=false
    var warning:(Boolean)->Unit={}
    var lens:Bitmap?=null
    var guide:String=""
    var points=mapOf<Int,Dot>()
    var lines=emptyList<Pair<Int,Int>>()
    var hit:(Dot,Int,Int)->Unit={_,_,_->}
    var tool=false
    var selectOnly=false
    var activePerson=-1
    var showHeight=false
    var brushRadius=0f
    var lockMarks=emptyList<Triple<Dot,Dot,Float>>()
    private val density=resources.displayMetrics.density
    private val pen=Paint(Paint.ANTI_ALIAS_FLAG)
    private var selected=-1
    private var cursor:Dot?=null
    private val rect get()=photo.displayRect
    private fun sx(p:Dot)=rect.left+rect.width()*p.x
    private fun sy(p:Dot)=rect.top+rect.height()*p.y
    private val graphRect get()=RectF(9*density,9*density,143*density,75*density)
    override fun onDraw(c:Canvas){
        val r=rect
        if(r.isEmpty || photo.comparing)return
        val d=density
        if(histogram)graph?.let{hist->
            hist.clipping?.let{c.drawBitmap(it,null,r,null)}
            val box=graphRect
            pen.color=0xad10151a.toInt()
            c.drawRoundRect(box,10*d,10*d,pen)
            box.inset(9*d,8*d)
            for(i in 1..3)hist.bars(c,box,i,listOf(0,0x80ff685e.toInt(),0x805bfac3.toInt(),0x805e98ff.toInt())[i])
            pen.textSize=10*d;pen.textAlign=Paint.Align.CENTER
            pen.color=if(low)Color.CYAN else Color.WHITE;c.drawText("◀",box.left,box.top+7*d,pen)
            pen.color=if(high)Color.RED else Color.WHITE;c.drawText("▶",box.right,box.top+7*d,pen)
        }
        lens?.let{
            val left=width-it.width-10*d
            pen.color=Color.WHITE
            c.drawRoundRect(left-2,10*d-2,width-10*d+2,10*d+it.height+2,3*d,3*d,pen)
            c.drawBitmap(it,left,10*d,null)
        }
        c.save();c.clipRect(r)
        pen.strokeCap=Paint.Cap.ROUND
        pen.color=0x7044deff
        if(lockMarks.isNotEmpty()){
            c.saveLayer(r,null)
            val eraser=PorterDuffXfermode(PorterDuff.Mode.CLEAR)
            for((a,b,w) in lockMarks){
                pen.strokeWidth=abs(w)*min(r.width(),r.height())
                pen.xfermode=if(w<0)eraser else null
                if(a==b)c.drawPoint(sx(a),sy(a),pen) else c.drawLine(sx(a),sy(a),sx(b),sy(b),pen)
            }
            pen.xfermode=null
            c.restore()
        }
        pen.strokeWidth=1.3f*d;pen.color=0xdefafafa.toInt()
        for((i,j) in lines){
            val a=points[i] ?: continue;val b=points[j] ?: continue
            c.drawLine(sx(a),sy(a),sx(b),sy(b),pen)
        }
        for((i,p) in points){
            val x=sx(p);val y=sy(p)
            if(showHeight)c.drawLine(r.left,y,r.right,y,pen)
            val active=selectOnly && i==activePerson
            pen.color=if(active)context.tones.action else 0xbb132025.toInt()
            c.drawCircle(x,y,if(selectOnly)13*d else 9*d,pen)
            if(selectOnly){
                pen.color=if(active)context.tones.base else Color.WHITE
                pen.textSize=13*d;pen.textAlign=Paint.Align.CENTER
                c.drawText((i+1).toString(),x,y+4*d,pen)
            }else{
                pen.color=Color.WHITE;c.drawCircle(x,y,6*d,pen)
                pen.color=context.tones.action;c.drawCircle(x,y,4*d,pen)
            }
        }
        cursor?.let{
            pen.style=Paint.Style.STROKE;pen.color=Color.WHITE;pen.strokeWidth=1.3f*d
            c.drawCircle(sx(it),sy(it),max(4*d,brushRadius*min(r.width(),r.height())),pen)
            pen.style=Paint.Style.FILL
        }
        c.restore()
        if(guide.isNotEmpty()){
            pen.textSize=12*d;pen.textAlign=Paint.Align.CENTER;val w=pen.measureText(guide)/2+13*d
            pen.color=0xc5000000.toInt()
            c.drawRoundRect(width/2-w,height-39*d,width/2+w,height-10*d,15*d,15*d,pen)
            pen.color=Color.WHITE;c.drawText(guide,width*.5f,height-20*d,pen)
        }
    }
    override fun onTouchEvent(e:MotionEvent):Boolean{
        val action=e.actionMasked
        val r=rect
        if(action==MotionEvent.ACTION_DOWN){
            if(histogram && graphRect.contains(e.x,e.y)){warning(e.x<graphRect.centerX());selected=-2;return true}
            if(!tool || !r.contains(e.x,e.y))return false
            fun distance(p:Dot)=hypot(if(showHeight)0f else sx(p)-e.x,sy(p)-e.y)
            selected=points.minByOrNull{distance(it.value)}?.takeIf{distance(it.value)<32*density}?.key ?: -1
            if(selectOnly && selected<0)return false
        }
        if(selected == -2)return true
        val p=Dot(((e.x-r.left)/r.width()).coerceIn(0f,1f),((e.y-r.top)/r.height()).coerceIn(0f,1f))
        cursor=if(action==MotionEvent.ACTION_UP || action==MotionEvent.ACTION_CANCEL)null else p
        hit(p,action,selected)
        invalidate();return true
    }
}
