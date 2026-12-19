import 'models/tts_voice.dart';
import 'qwen_session.dart';

// Chinese system voices and regional availability from Model Studio:
// https://help.aliyun.com/zh/model-studio/qwen-audio-tts-voice-list
// https://help.aliyun.com/zh/model-studio/cosyvoice-voice-list
abstract final class BailianVoices {
  static TtsVoice _voice(
          String id, String name, String gender, String detail) =>
      TtsVoice(
          shortName: id,
          name: name,
          gender: gender,
          locale: 'zh-CN',
          description: detail);

  static final _qwen = List<TtsVoice>.unmodifiable([
    _voice('longanhuan_v3.1', '龙安欢', 'Female', ''),
    _voice('xunanchuan_v3.1', '许南川', 'Male', ''),
    _voice('longanlingxin_v3.1', '龙安灵心', 'Female', ''),
    _voice('longanfengyue_v3.1', '龙安风悦', 'Female', ''),
  ]);

  static final _qwenBeijing = List<TtsVoice>.unmodifiable([
    ..._qwen,
    _voice('yuxiaoyun_v3.1', '于小云', 'Female', '元气、亲切、自然'),
    _voice('qiaoxiaojiao_v3.1', '乔小娇', 'Female', '俏丽、可爱 · 有声书'),
    _voice('xiaxiaochen_v3.1', '夏小晨', 'Female', '元气、明亮 · 有声书'),
    _voice('anmingyuan_v3.1', '安明远', 'Male', '清亮、自然 · 有声书'),
    _voice('wenhuaiqing_v3.1', '温怀清', 'Female', '清亮、柔和'),
    _voice('anxiaolan_v3.1', '安小岚', 'Female', '清甜、纯净 · 有声书'),
    _voice('xieshurou_v3.1', '谢舒柔', 'Female', '柔和、自然、知性 · 有声书'),
    _voice('baiqinglan_v3.1', '白清岚', 'Female', '明亮、清纯'),
    _voice('xuyuyuan_v3.1', '许玉远', 'Female', '知性、成熟、质感 · 有声书'),
    _voice('anruorou_v3.1', '安若柔', 'Female', '气声、知性'),
    _voice('wenhuaizhi_v3.1', '闻怀之', 'Female', '稳重、成熟 · 有声书'),
    _voice('xiaoxingzhi_v3.1', '萧行之', 'Female', '端庄、贵气 · 有声书'),
    _voice('guyunshu_v3.1', '顾云舒', 'Female', '成熟、稳重 · 有声书'),
    _voice('huozhuoshi_v3.1', '霍拙石', 'Male', '清亮 · 有声书'),
    _voice('yeqinghe_v3.1', '叶清禾', 'Female', '亲切、温柔 · 有声书'),
    _voice('yunhuanhuan_v3.1', '云欢欢', 'Female', '高亢、热情 · 有声书'),
    _voice('xuxiaoqiao_v3.1', '徐小俏', 'Female', '自然、俏皮 · 有声书'),
    _voice('baianran_v3.1', '白安然', 'Female', '低沉、浑厚、气声 · 有声书'),
    _voice('xuyanchu_v3.1', '许言初', 'Female', '沉稳、磁性 · 有声书'),
    _voice('yezhiqing_v3.1', '叶知晴', 'Female', '轻快、自然'),
    _voice('andi_v3.1', '安迪', 'Male', 'ABC口音'),
    _voice('anyuqing_v3.1', '安语晴', 'Female', '甜妹'),
    _voice('linxiaoling_v3.1', '林小灵', 'Female', '甜妹'),
    _voice('longfeifei_v3.1', '龙菲菲', 'Female', '甜妹'),
    _voice('longjing_v3.1', '龙婧', 'Female', '质感、沉稳'),
    _voice('longqiang_v3.1', '龙嫱', 'Female', '浪漫、风情'),
    _voice('longyan_v3.1', '龙颜', 'Female', '温暖、自然、亲切'),
    _voice('longxiaobai_v3.1', '龙小白', 'Female', '磁性、质感'),
    _voice('longyue_v3.1', '龙悦', 'Female', '温暖、磁性 · 有声书'),
    _voice('longcheng_v3.1', '龙橙', 'Male', '智慧、磁性'),
    _voice('longlaotie_v3.1', '龙老铁', 'Male', '东北、直率'),
    _voice('longshao_v3.1', '龙邵', 'Male', '积极、元气'),
    _voice('longshu_v3.1', '龙书', 'Male', '沉稳、磁性'),
    _voice('longze_v3.1', '龙泽', 'Male', '温暖、元气、自然'),
    _voice('longhao_v3.1', '龙浩', 'Male', '多情、忧郁'),
    _voice('longjin_v3.1', '龙津', 'Male', '优雅、温润'),
    _voice('longnan_v3.1', '龙楠', 'Male', '睿智 · 有声书'),
    _voice('longshuo_v3.1', '龙硕', 'Male', '博才、干练'),
    _voice('longtian_v3.1', '龙天', 'Male', '磁性、理智'),
    _voice('longxiaocheng_v3.1', '龙小诚', 'Male', '磁性、低音'),
    _voice('longke_v3.1', '龙可', '儿童', '懵懂'),
    _voice('loongbella_v3.1', 'Bella', 'Female', '干练、磁性、知性'),
    _voice('longanyuanfei_v3.1', '龙安元妃', 'Female', '高傲妃子音'),
    _voice('longjielidou_v3.1', '龙杰力豆', 'Male', '天真男童音'),
    _voice('longanlingxi_v3.1', '龙安灵希', 'Female', '可爱甜美音'),
    _voice('longhuohuo_v3.1', '龙火火', 'Male', '顽皮少年音'),
    _voice('longyingtao_v3.1', '龙应桃', 'Female', '温柔淡定女'),
    _voice('longanya_v3.1', '龙安雅', 'Female', '高雅气质女'),
    _voice('longwan_v3.1', '龙婉', 'Female', '细腻柔声女'),
    _voice('longxing_v3.1', '龙星', 'Female', '温婉邻家女'),
    _voice('longhua_v3.1', '龙华', 'Female', '元气甜美女'),
    _voice('longhan_v3.1', '龙寒', 'Male', '温暖痴情男'),
    _voice('longanzhi_v3.1', '龙安智', 'Male', '睿智轻熟男'),
    _voice('longzhe_v3.1', '龙哲', 'Male', '呆板大暖男'),
    _voice('longanyang_v3.1', '龙安洋', 'Male', '阳光大男孩'),
    _voice('libai_v3.1', '李白', 'Male', '古代诗仙男'),
    _voice('longling_v3.1', '龙铃', 'Female', '稚气呆板女'),
    _voice('longniuniu_v3.1', '龙牛牛', 'Male', '阳光男童声 · 有声书'),
    _voice('longshanshan_v3.1', '龙闪闪', 'Male', '戏剧化童声 · 有声书'),
    _voice('longpaopao_v3.1', '龙泡泡', 'Female', '童声 · 飞天泡泡音'),
    _voice('loongstella_v3.1', 'loongstella', 'Female', '飒爽利落女'),
    _voice('longyuan_v3.1', '龙媛', 'Female', '温暖治愈女 · 有声书'),
    _voice('longmiao_v3.1', '龙妙', 'Female', '抑扬顿挫女 · 有声书'),
    _voice('longsanshu_v3.1', '龙三叔', 'Male', '沉稳质感男 · 有声书'),
    _voice('longanli_v3.1', '龙安莉', 'Female', '利落从容女'),
    _voice('longanwen_v3.1', '龙安温', 'Female', '优雅知性女'),
    _voice('longanlang_v3.1', '龙安朗', 'Male', '清爽利落男'),
    _voice('longxiaoxia_v3.1', '龙小夏', 'Female', '沉稳权威女'),
    _voice('longanchong_v3.1', '龙安冲', 'Male', '激情推销男'),
  ]);

  static final _cosy = List<TtsVoice>.unmodifiable([
    _voice('longanhuan', '龙安欢', 'Female', '欢脱元气女'),
    _voice('longanyang', '龙安洋', 'Male', '阳光大男孩'),
  ]);

  static final _cosySingapore = List<TtsVoice>.unmodifiable([
    ..._cosy,
    _voice('longhuhu_v3', '龙呼呼', 'Female', '天真烂漫女童'),
    _voice('longjielidou_v3', '龙杰力豆', 'Male', '阳光顽皮男'),
    _voice('longshanshan_v3', '龙闪闪', '其他', '戏剧化童声'),
    _voice('longniuniu_v3', '龙牛牛', 'Male', '阳光男童声'),
    _voice('longanyue_v3', '龙安粤', 'Male', '欢脱粤语男'),
    _voice('longshange_v3', '龙陕哥', 'Male', '陕西话 · 陕北男声'),
    _voice('longanmin_v3', '龙安闽', 'Female', '闽南话 · 清纯女声'),
    _voice('longyingxiao_v3', '龙应笑', 'Female', '清甜推销女'),
    _voice('longyingxun_v3', '龙应询', 'Male', '年轻青涩男'),
    _voice('longyingtao_v3', '龙应桃', 'Female', '温柔淡定女'),
    _voice('longanyun_v3', '龙安昀', 'Male', '居家暖男'),
    _voice('longanwen_v3', '龙安温', 'Female', '优雅知性女'),
    _voice('longanli_v3', '龙安莉', 'Female', '利落从容女'),
    _voice('longanlang_v3', '龙安朗', 'Male', '清爽利落男'),
    _voice('longyingmu_v3', '龙应沐', 'Female', '优雅知性女'),
    _voice('longhua_v3', '龙华', 'Female', '元气甜美女'),
    _voice('longwan_v3', '龙婉', 'Female', '细腻柔声女'),
    _voice('longanzhi_v3', '龙安智', 'Male', '睿智轻熟男'),
    _voice('longanya_v3', '龙安雅', 'Female', '高雅气质女'),
    _voice('longanqin_v3', '龙安亲', 'Female', '亲和活泼女'),
    _voice('longwanjun_v3', '龙婉君', 'Female', '细腻柔声女'),
    _voice('longyichen_v3', '龙逸尘', 'Male', '洒脱活力男'),
    _voice('longlaobo_v3', '龙老伯', 'Male', '沧桑岁月爷'),
    _voice('longlaoyi_v3', '龙老姨', 'Female', '烟火从容阿姨'),
    _voice('longjiqi_v3', '龙机器', '其他', '呆萌机器人'),
    _voice('longhouge_v3', '龙猴哥', 'Male', '经典猴哥'),
    _voice('longdaiyu_v3', '龙黛玉', 'Female', '娇率才女音'),
    _voice('longanxuan_v3', '龙安宣', 'Female', '经典直播女'),
  ]);

  static final _cosyBeijing = List<TtsVoice>.unmodifiable([
    ..._cosySingapore,
    _voice('longanhuan_v3', '龙安欢（V3）', 'Female', '欢脱元气女'),
    _voice('longpaopao_v3', '龙泡泡', '其他', '童声 · 飞天泡泡音'),
    _voice('longxian_v3', '龙仙', 'Female', '豪放可爱女'),
    _voice('longling_v3', '龙铃', 'Female', '稚气呆板女'),
    _voice('longjiaxin_v3', '龙嘉欣', 'Female', '优雅粤语女'),
    _voice('longjiayi_v3', '龙嘉怡', 'Female', '知性粤语女'),
    _voice('longlaotie_v3', '龙老铁', 'Male', '东北直率男'),
    _voice('longfei_v3', '龙飞', 'Male', '热血磁性男'),
    _voice('longyingjing_v3', '龙应静', 'Female', '低调冷静女'),
    _voice('longyingling_v3', '龙应聆', 'Female', '温和共情女'),
    _voice('longxiaochun_v3', '龙小淳', 'Female', '知性积极女'),
    _voice('longxiaoxia_v3', '龙小夏', 'Female', '沉稳权威女'),
    _voice('longyumi_v3', 'YUMI', 'Female', '正经青年女'),
    _voice('longantai_v3', '龙安台', 'Female', '嗲甜台湾女'),
    _voice('longcheng_v3', '龙橙', 'Male', '智慧青年男'),
    _voice('longze_v3', '龙泽', 'Male', '温暖元气男'),
    _voice('longzhe_v3', '龙哲', 'Male', '呆板大暖男'),
    _voice('longyan_v3', '龙颜', 'Female', '温暖春风女'),
    _voice('longxing_v3', '龙星', 'Female', '温婉邻家女'),
    _voice('longtian_v3', '龙天', 'Male', '磁性理智男'),
    _voice('longqiang_v3', '龙嫱', 'Female', '浪漫风情女'),
    _voice('longfeifei_v3', '龙菲菲', 'Female', '甜美娇气女'),
    _voice('longhao_v3', '龙浩', 'Male', '多情忧郁男'),
    _voice('longanrou_v3', '龙安柔', 'Female', '温柔闺蜜女'),
    _voice('longhan_v3', '龙寒', 'Male', '温暖痴情男'),
    _voice('longanling_v3', '龙安灵', 'Female', '思维灵动女'),
    _voice('longmiao_v3', '龙妙', 'Female', '抑扬顿挫女'),
    _voice('longsanshu_v3', '龙三叔', 'Male', '沉稳质感男'),
    _voice('longyuan_v3', '龙媛', 'Female', '温暖治愈女'),
    _voice('longyue_v3', '龙悦', 'Female', '温暖磁性女'),
    _voice('longxiu_v3', '龙修', 'Male', '博才说书男'),
    _voice('longnan_v3', '龙楠', 'Male', '睿智青年男'),
    _voice('longanran_v3', '龙安燃', 'Female', '活泼质感女'),
    _voice('longshuo_v3', '龙硕', 'Male', '博才干练男'),
    _voice('longshu_v3', '龙书', 'Male', '沉稳青年男'),
    _voice('loongbella_v3', 'Bella3.0', 'Female', '精准干练女'),
  ]);

  static List<TtsVoice> available(BailianModel model, String region) =>
      switch (model) {
        BailianModel.plus => _qwen,
        BailianModel.flash => region == 'cn-beijing' ? _qwenBeijing : _qwen,
        BailianModel.cosyPlus => _cosy,
        BailianModel.cosyFlash =>
          region == 'cn-beijing' ? _cosyBeijing : _cosySingapore,
      };

  static List<TtsVoice> search(List<TtsVoice> voices, String input) {
    final query = input.trim().toLowerCase();
    if (query.isEmpty) return voices;
    return voices
        .where((v) =>
            v.name.toLowerCase().contains(query) ||
            v.shortName.toLowerCase().contains(query) ||
            v.description.toLowerCase().contains(query))
        .toList();
  }
}
