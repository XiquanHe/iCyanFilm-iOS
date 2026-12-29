package studio.luma.film

import studio.luma.film.ToolFamily.*

// Display order belongs to this catalogue. Never use its enum ordinals in projects or JNI.
internal enum class ToolFamily(val label:String,val portrait:Boolean=false){
    BASIC("基础"), ADVANCED("精调"), DETAIL("细节"), EFFECT("效果"), CORRECTION("校正"),
    HEAD("头部",true), BODY("身型",true), EYES("眼部精修",true), SKIN("美肤",true),
    HAIRSTYLE("发型",true), COSMETICS("妆容",true), LIGHTING("布光",true), MANUAL("手动精修",true)
}

internal enum class ToolPage(
    val family:ToolFamily,
    val label:String,
    val sliders:List<Int> = emptyList(),
    val options:List<Int> = emptyList(),
    val keywords:String = ""
) {
    LIGHT(BASIC,"光影",listOf(1,16,17,2,3,4,60,61),keywords="亮度 明暗"),
    COLOR(BASIC,"色彩",listOf(5,22,6,7),keywords="冷暖 饱和度"),
    TEXTURE(BASIC,"质感",listOf(18,19,20,10,15),keywords="去雾 褪色 直闪 闪光灯"),
    CURVE(ADVANCED,"曲线",keywords="RGB 红 绿 蓝 亮度 取点 数值"),
    HSL(ADVANCED,"HSL",options=(32..55).toList(),keywords="八色 色相 饱和度 明度 取色 红 橙 黄 绿 青 蓝 紫 洋红"),
    TONING(ADVANCED,"分色",options=(23..31)+(96..97),keywords="色轮 色彩分级 色调分离 阴影 中间灰 高光 色相 饱和度 明度 混合 平衡"),
    PICKER(ADVANCED,"选色",listOf(108,109,110)+(102..107),keywords="取色 取色蒙版 范围预览"),
    DENOISE(DETAIL,"降噪",listOf(82,83,84),keywords="去噪"),
    SHARPEN(DETAIL,"锐化",listOf(21,85,86)),
    GRAIN(EFFECT,"颗粒",listOf(8,87,88,89),keywords="胶片颗粒"),
    VIGNETTE(EFFECT,"暗角",listOf(9)+(90..95)),
    DEVELOP(CORRECTION,"显影",listOf(81,78,79,80,112,113,114),listOf(77,101,6,7),
        "RAW 原白平衡 自动 灰点 sRGB Display P3 色彩空间 配置 三色校准 自定义"),
    LENS(CORRECTION,"光学",listOf(98,99,100,115,116),keywords="镜头配置"),

    // Portrait pages own each project slot once. Contextual buttons (joint
    // guides, eye calibration, etc.) may link to the same slot from other pages.
    SHAPE(HEAD,"整体比例",listOf(SMALL_HEAD,140,12,141,142,163),keywords="脸型 缩头 头身比 头部大小"),
    CONTOUR(HEAD,"面部轮廓",listOf(145,144,143,64,65,146,147),keywords="脸型 下巴长度"),
    NOSE(HEAD,"鼻部",listOf(66)+(149..154),keywords="五官"),
    MOUTH(HEAD,"唇齿",(155..162).toList(),keywords="五官 嘴唇 微笑 美牙"),
    NECK(BODY,"肩颈",(208..213).toList(),keywords="脖子 肩膀"),
    TRUNK(BODY,"躯干",listOf(14,218,217,67,219,220,216,221,222),listOf(233,238),"身形 瘦肚子 腰腹 关节"),
    ARMS(BODY,"手臂",listOf(68,214,215,227,228),keywords="瘦手臂 左臂 右臂 肩臂 分侧"),
    LEGS(BODY,"腿部",listOf(69,70,225,226,223)+(229..232),keywords="瘦腿 左右腿 分侧"),
    HEIGHT(BODY,"身高",listOf(224,234,235),keywords="增高 长腿 增高范围"),

    EYE_SHAPE(EYES,"眼型",listOf(62,63)+(164..170),keywords="大眼 眼睛"),
    BRIGHT_EYES(EYES,"亮眼",listOf(13,171,172,173,182,183),(71..76).toList(),"校准双眼 虹膜 左右眼"),
    EYE_DETAIL(EYES,"眼周",(174..177).toList()),
    IRIS(EYES,"美瞳",options=listOf(58,59),keywords="琥珀 雾蓝 橄榄 烟紫 可可"),
    GLINT(EYES,"眼神光",(178..181).toList(),listOf(56,57),"双点 窗光 环形 星芒 反光细节"),

    SMOOTH(SKIN,"磨皮",listOf(FACE_SKIN,BODY_SKIN,135,139),listOf(127),"自然 柔滑 精细 肤质"),
    BLEMISH(SKIN,"祛瑕",listOf(129,131),keywords="祛痘 去油光"),
    COMPLEXION(SKIN,"肤色",listOf(128,132,133,134,136),keywords="均肤 美白"),
    AGING(SKIN,"抗老",listOf(130,137,138),keywords="祛皱 除皱 淡纹"),

    VOLUME(HAIRSTYLE,"发量",listOf(192,194),keywords="美发 头发"),
    DYE(HAIRSTYLE,"发色",listOf(195,197),keywords="染发"),
    STRANDS(HAIRSTYLE,"发质",listOf(196,193,198)),
    HAIRLINE(HAIRSTYLE,"发际线",listOf(148)),

    LIPS(COSMETICS,"唇妆",listOf(199,200,201),keywords="口红"),
    BROWS(COSMETICS,"眉妆",listOf(203,236),keywords="眉毛"),
    EYESHADOW(COSMETICS,"眼妆",listOf(204,239)),
    BLUSH(COSMETICS,"腮红",listOf(202,237)),
    SCULPT(COSMETICS,"修容",listOf(205,206,207)),

    RELIGHT(LIGHTING,"光型",options=listOf(184),keywords="自然 窗光 蝴蝶 伦勃朗 轮廓 闪光 暖阳"),
    SOURCE(LIGHTING,"光源",(185..188).toList(),keywords="拖动光源 补光"),
    SHADING(LIGHTING,"光影",(189..191).toList()),

    WARP(MANUAL,"液化",keywords="推拉 放大 收缩 还原"),
    SPOT(MANUAL,"点修",keywords="融合 仿制 重新取样 消除笔 修复"),
    PROTECT(MANUAL,"保护笔",keywords="锁定 解锁 保护");

    val levels=sliders+options
    val siblings get()=byFamily.getValue(family)
    val brushKinds get()=when(this){
        SPOT->6..7; WARP->0..3; PROTECT->4..5
        else->IntRange.EMPTY
    }
    companion object {
        private val byFamily=entries.groupBy{it.family}
        val grade=byFamily.filterKeys{!it.portrait}
        val mask=grade-CORRECTION
        val portrait=byFamily.filterKeys{it.portrait}
        val portraitSliders=portrait.values.flatten().flatMap{page->page.sliders.map{it to page}}.toMap()
    }
}

// Head pages have their own sibling strip but share the Body module at the root.
internal class ToolGroup private constructor(val label:String,vararg items:ToolPage){
    val pages=items.toList()
    val family=pages.first().family.let{if(it==HEAD)BODY else it}

    companion object {
        private fun direct(page:ToolPage)=ToolGroup(page.label,page)
        val grade=listOf(
            direct(ToolPage.LIGHT),direct(ToolPage.COLOR),direct(ToolPage.TEXTURE),
            direct(ToolPage.HSL),direct(ToolPage.TONING),direct(ToolPage.CURVE),direct(ToolPage.PICKER),
            ToolGroup("细节",ToolPage.DENOISE,ToolPage.SHARPEN),
            direct(ToolPage.GRAIN),direct(ToolPage.VIGNETTE),direct(ToolPage.DEVELOP),direct(ToolPage.LENS)
        )
        val mask=grade.filter{it.pages.first().family!=CORRECTION}
        val portrait=ToolPage.portrait.filterKeys{it!=HEAD}.map{(family,pages)->
            val children=if(family==BODY)ToolPage.portrait.getValue(HEAD)+pages else pages
            ToolGroup(family.label,*children.toTypedArray())
        }
        private val byPage=(grade+portrait).flatMap{group->group.pages.map{it to group}}.toMap()
        fun of(page:ToolPage)=byPage.getValue(page)
    }
}

// The body directory is a real navigation step. Entering the head or jumping
// there via search must lead back to that directory, not straight to the photo.
internal class PortraitNavigation {
    private val last=mutableMapOf<ToolFamily,ToolPage>()
    var lastModule:ToolFamily?=null
        private set
    var lastBody:ToolPage?=null
        private set
    var page:ToolPage?=null
        private set
    var bodyDirectory=false
        private set
    val root get()=page==null && !bodyDirectory
    val lastHead get()=last[HEAD] ?: ToolPage.SHAPE
    fun remembered(family:ToolFamily)=last[family] ?: ToolPage.portrait.getValue(family).first()

    fun enter(group:ToolGroup){
        val family=group.family
        lastModule=family
        if(family==BODY){
            page=lastBody?.takeIf{it.family==BODY}
            bodyDirectory=page==null
        }else select(remembered(family))
    }
    fun select(next:ToolPage){
        require(next.family.portrait)
        page=next
        bodyDirectory=false
        last[next.family]=next
        lastModule=ToolGroup.of(next).family
        if(lastModule==BODY)lastBody=next
    }
    fun back():Boolean {
        if(root)return false
        bodyDirectory=page?.family==HEAD
        page=null
        return true
    }
}
