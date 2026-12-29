package studio.luma.film

import kotlin.math.*

const val MAX_MASKS=12
const val COUNT=240
const val MARKS=224
val maskNames=listOf("面部","身体","天空","地面","人物","背景","身体皮肤","头发","衣服","眼睛","嘴唇","牙齿","植被","建筑","水面")
val ratios=listOf("原始","1:1","4:5","3:4","2:3","9:16","5:4","4:3","3:2","16:9","2.39:1")
private val aspects=listOf(0.0,1.0,.8,.75,2.0/3,9.0/16,1.25,4.0/3,1.5,16.0/9,2.39)

// A single inverse homography, expressed in original-image coordinates. Fit all
// four corners first so rotation and perspective cannot introduce blank wedges.
data class Geometry(val turns:Int=0,val ratio:Int=0,val angle:Int=0,val vertical:Int=0,
    val horizontal:Int=0,val zoom:Int=0,val x:Int=0,val y:Int=0,val edge:Int=0,val mirror:Boolean=false) {
    fun transform(w:Int,h:Int,preview:Int=0):FloatArray {
        val aspect=if(ratio==0) (if(turns%2==0)w.toDouble()/h else h.toDouble()/w) else aspects[ratio]
        val rad=Math.toRadians(turns*90+angle*.45)
        val a=cos(rad)*aspect*(if(mirror)-1 else 1)
        val b=sin(rad)
        val c=-sin(rad)*aspect*(if(mirror)-1 else 1)
        val d=cos(rad)
        val p=horizontal*.0026
        val q=vertical*.0026
        var boundX=0.0
        var boundY=0.0
        for(i in listOf(-1,1))for(j in listOf(-1,1)){
            val z=1+p*i+q*j
            boundX=max(boundX,abs((a*i+b*j)/z))
            boundY=max(boundY,abs((c*i+d*j)/z))
        }
        val scale=min(w/boundX,h/boundY)/(1+zoom*.025)
        val originX=.5+x*.005*max(0.0,1-scale*boundX/w)
        val originY=.5+y*.005*max(0.0,1-scale*boundY/h)
        val limit=listOf(edge,preview).filter{it>0}.minOrNull() ?: 65535
        val height=min(scale,limit/max(1.0,aspect))
        val ow=max(1,(height*aspect).roundToInt())
        val oh=max(1,height.roundToInt())
        return floatArrayOf(ow.toFloat(),oh.toFloat(),originX.toFloat(),originY.toFloat(),
            (a*scale*.5/w).toFloat(),(b*scale*.5/w).toFloat(),(c*scale*.5/h).toFloat(),(d*scale*.5/h).toFloat(),
            p.toFloat(),q.toFloat())
    }
}
data class Knot(val x:Int,val y:Int)
val diagonal=listOf(Knot(0,0),Knot(255,255))
typealias Curve=List<Knot>

// Shape-preserving cubic Hermite segments avoid ringing around flat points.
fun Curve.table():FloatArray {
    val slopes=zipWithNext { a,b -> (b.y-a.y).toFloat()/(b.x-a.x) }
    val tangent=indices.map { k ->
        val l=slopes[max(0,k-1)]
        val r=slopes[min(k,slopes.lastIndex)]
        if(l*r<=0)0f else 2*l*r/(l+r)
    }
    var k=0
    return FloatArray(256){x->
        if(x>get(k+1).x) k++
        val left=get(k);val right=get(k+1)
        val dx=right.x-left.x
        val t=(x-left.x).toFloat()/dx
        val j=1-t
        (left.y*j*j*(1+2*t)+right.y*t*t*(1+2*j)+dx*t*j*(tangent[k]*j-tangent[k+1]*t))/255f
    }
}
fun <T> List<T>.replacing(i:Int,v:T)=toMutableList().also{it[i]=v}.toList()
val defaults=List(COUNT){if(it==0)80 else 0}
data class Grade(val levels:List<Int> = defaults,val curves:List<Curve> = List(5){diagonal},val opacity:Int=100,val area:Area?=null,val enabled:Boolean=true) {
    fun set(i:Int,v:Int)=copy(levels=levels.replacing(i,v))
    fun put(out:FloatArray,offset:Int,film:Film?){
        val mix=if(film==null || film.id==0) 0f else levels[0]/100f
        for(i in levels.indices){
            val extra=if(film==null)0 else when(i){8->film.grain;9->film.vignette;else->film.offsets[i] ?: 0}
            out[offset+i]=when(i){
                0->mix
                1->(levels[i]+extra*mix)*.03f
                56,58->levels[i].toFloat()
                else->(levels[i]+extra*mix)/100f
            }
            if(i in 8..10 || i==15)out[offset+i]=out[offset+i].coerceIn(0f,1f)
        }
        out[offset+COUNT]=opacity*.01f
        curves.forEachIndexed { i,curve ->
            if(curve!=diagonal){
                val pos=offset+COUNT+1+i*257
                out[pos]=1f
                curve.table().copyInto(out,pos+1)
            }
        }
    }
}
// Keep the existing 240-value layout. Unused slots in older edits default to zero.
internal const val FACE_SKIN=11
internal const val BODY_SKIN=118
internal const val SMALL_HEAD=117
val portraitKeys=listOf(11,12,13,14,56,57,58,59)+(62 until 77)+SMALL_HEAD+BODY_SKIN+(127 until COUNT)
// Calibration and height guides belong to the subject in this photo.
internal val portraitPresetKeys=portraitKeys.filterNot { it in 71..76 || it in 234..235 }.toSet()

private fun Grade.colorOnly()=copy(levels=levels.mapIndexed { key,v->
    if(key in portraitKeys || key==111)defaults[key] else v
})

data class Edit(val film:Film,val global:Grade=Grade(),val geometry:Geometry=Geometry(),
                val masks:Map<Int,Grade> = emptyMap(),val finish:Finish=Finish(),
                val people:List<Subject> = emptyList(),val brushes:List<Retouch> = emptyList()) {
    val levels get()=global.levels
    fun set(i:Int,v:Int)=copy(global=global.set(i,v))
    fun layer(id:Int)=if(id<0)global else masks[id] ?: Grade()
    // Older projects represent an automatic selection by the layer ID alone.
    // Resetting its last slider must not remove that selection.
    fun update(id:Int,g:Grade)=when{
        id<0->copy(global=g)
        id !in masks && g==Grade()->this
        else->copy(masks=masks+(id to g))
    }
    fun asPreset()=Edit(film,global.colorOnly(),masks=masks.mapValues { it.value.colorOnly() })

    // Person zero uses the main grade. Remaining subjects have independent levels.
    fun portraitPreset(original:Film,index:Int=0):Edit {
        val source=if(index==0)levels else people[index].levels
        return Edit(original,Grade(defaults.mapIndexed { key,v->if(key in portraitPresetKeys)source[key] else v }))
    }
    fun applyPortraitPreset(preset:Edit,subjects:List<Subject>,index:Int):Edit {
        require(index in subjects.indices)
        val old=if(index==0)levels else subjects[index].levels
        val next=old.mapIndexed { key,v->if(key in portraitPresetKeys)preset.levels[key] else v }
        return if(index==0)copy(global=global.copy(levels=next),people=subjects)
            else copy(people=subjects.replacing(index,subjects[index].copy(levels=next)))
    }
    fun applyPreset(preset:Edit)=preset.copy(people=people,brushes=brushes,geometry=geometry,finish=finish,global=preset.global.copy(
        levels=preset.levels.mapIndexed { i,v->if(i in portraitKeys)levels[i] else v }))
    fun params(marks:FloatArray,transform:FloatArray,overlay:Int):FloatArray {
        val stride=COUNT+1+5*257
        val extra=brushes.filter{it.kind !in 4..5}
        var pos=12+MARKS+stride*(1+MAX_MASKS)
        val data=FloatArray(pos+2+(COUNT+MARKS)*people.size+8*extra.size)
        data[pos++]=people.size.toFloat()
        data[pos++]=extra.size.toFloat()
        people.forEachIndexed { i,person->
            val values=if(i==0) levels else person.levels
            for(key in portraitKeys)data[pos+key]=values[key]/(if(key==56 || key==58)1f else 100f)
            pos+=COUNT
            for(point in person.points)data[pos++]=point
        }
        extra.forEach{it.pack(data,pos);pos+=8}
        transform.copyInto(data)
        data[10]=overlay.toFloat()
        data[11]=masks.filterValues{it.enabled}.keys.fold(0){bits,k->bits or (1 shl k)}.toFloat()
        if(people.isEmpty())marks.copyInto(data,12) else people[0].points.forEachIndexed{i,v->data[12+i]=v}
        global.put(data,12+MARKS,film)
        masks.forEach{(id,g)->g.put(data,12+MARKS+(id+1)*stride,null)}
        return data
    }
}
