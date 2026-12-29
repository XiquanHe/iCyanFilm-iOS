// Compiled inside Camera. Only send values advertised by the connected body.
// Keep camera identifiers separate from labels rendered by the mobile apps.
    static string valueText(const J &val){
        return val.is_string()?val.get<string>():val.is_number()?val.dump():"";
    }
    static string pretty(const string &key,const string &val){
        static const map<string,string> names={
            {"auto","自动"},{"multiAuto","多区自动"},{"daylight","日光"},{"shade","阴影"},
            {"cloud","阴天"},{"cloudy","阴天"},{"daylightFluorescent","日光色荧光灯"},
            {"dayWhiteFluorescent","昼白色荧光灯"},{"coolWhiteFluorescent","冷白荧光灯"},
            {"warmWhiteFluorescent","暖白荧光灯"},{"tungsten","钨丝灯"},{"cte","CTE"},
            {"colorTemp1","色温 1"},{"manual1","手动 1"},{"custom1","自定义 1"},{"custom2","自定义 2"},{"custom3","自定义 3"},
            {"multiauto_center","中央区域"},{"multiauto","多点自动"},{"spot","单点"},{"pinpoint","精确对焦"},
            {"tracking","追踪"},{"continuous","连续对焦"},{"manual","手动"},{"snap","快拍"},
            {"inf","无限远"},{"zone_select","区域选择"},{"off","标准"},{"col_vivid","鲜艳"},
            {"efc_monochrome","黑白"},{"efc_softMonochrome","柔和黑白"},{"efc_hardMonochrome","硬调黑白"},
            {"efc_highContrast","高对比黑白"},{"efc_posiFilm","正片"},{"efc_negaFilm","负片"},
            {"efc_bleachBypass","漂白旁路"},{"efc_retro","怀旧"},{"efc_HDRTone","HDR 色调"},
            {"col_custom1","自定义 1"},{"col_custom2","自定义 2"},{"multi","多区"},
            {"center","中央重点"},{"highlight","高光重点"}
        };
        auto it=names.find(val);if(it!=names.end())return it->second;
        if(key=="av" && !val.empty() && isdigit((unsigned char)val.front()))return "f/"+val;
        if(key=="tv" && !val.empty() && val.find_first_not_of("0123456789.")==string::npos){
            auto sep=val.find('.');
            if(sep!=string::npos && val.size()<12){
                int n=atoi(val.substr(0,sep).c_str()),d=atoi(val.substr(sep+1).c_str());
                if(n==1 && d>1)return "1/"+to_string(d);
                if(n>0 && d>0){
                    char label[32];snprintf(label,sizeof(label),"%g″",double(n)/d);
                    return label;
                }
            }
        }
        return val;
    }
    static J blank(){
        return {{"mode",""},{"battery",""},{"remaining",-1},{"focus",false},{"controls",J::array()}};
    }
    static J option(const string &key,const string &label,const string &id,const J &choices){
        J values=J::array();
        if(choices.is_array() && choices.size()>1 && choices.size()<=1024){
            set<string> seen;
            for(auto &entry:choices){
                auto v=valueText(entry);
                if(!v.empty() && v.size()<96 && seen.insert(v).second)
                    values.push_back({{"id",v},{"title",pretty(key,v)}});
            }
        }
        return {{"key",key},{"label",label},{"value",id},{"title",pretty(key,id)},{"choices",values}};
    }
    static int remaining(const J &p){
        if(!p.contains("storages") || !p["storages"].is_array())return -1;
        int total=-1;
        for(auto &s:p["storages"]){
            if(!s.is_object() || !s.value("equipped",true) || !s.value("available",true))continue;
            if(!s.value("writable",true)){total=max(total,0);continue;}
            if(!s.contains("remain") || !s["remain"].is_number_integer())return -1;
            total=max(total,s["remain"].get<int>());
        }
        return total;
    }
    static const string &grField(const string &key){
        static const map<string,string> keys={{"wb","WBMode"},{"iso","sv"},{"av","av"},{"tv","tv"},
            {"ev","xv"},{"af","focusSetting"},{"look","effect"},{"meter","meteringMode"}};
        return keys.at(key);
    }
    J ricohControls(J p){
        J data=blank(); data["mode"]=field(p,"exposureMode");
        auto orientation=field(p,"cameraOrientation");
        if(!orientation.empty())data["orientation"]=orientation;
        data["remaining"]=remaining(p);
        if(p["battery"].is_number())data["battery"]=valueText(p["battery"])+"%";
        data["focus"]=p["focusEffectiveArea"].is_array() && field(p,"focusMode")=="af";
        for(const auto &pair:vector<pair<string,string>>{{"iso","ISO"},{"wb","白平衡"},{"ev","曝光补偿"},
            {"av","光圈"},{"tv","快门"},{"af","对焦"},{"look","影像控制"},{"meter","测光"}}){
            auto &name=grField(pair.first);
            auto id=valueText(p[name]);
            if(id.empty())continue;
            auto choices=p[name+"List"];
            if(field(p,"operationMode")=="playback")choices=J::array();
            data["controls"].push_back(option(pair.first,pair.second,id,choices));
        }
        return data;
    }
    static void requireChoice(const J &info,const string &key,const string &val){
        for(auto &item:info.at("controls"))if(item.at("key")==key){
            for(auto &v:item.at("choices"))if(v.at("id")==val)return;
        }
        fail("机身当前不支持该档位，请核对拍摄模式");
    }
    void controlCommand(int op,const string &arg){
        J cmd=op==CW_ADJUST?J::parse(arg):J::object();
        auto key=field(cmd,"key"),val=field(cmd,"value");
        if(nk){
            int status=op==CW_CONTROLS?nk_controls(nk):nk_set_control(nk,key.c_str(),val.c_str());
            if(status)fail(nk_error(nk));
            result=nk_result(nk);return;
        }
        J info=blank();
        if(brand=="ricoh"){
            info=ricohControls(request("/v1/props"));
            if(op==CW_ADJUST){
                requireChoice(info,key,val);
                if(val.find_first_not_of("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_+-./")!=string::npos)
                    fail("机身返回的档位无法写入");
                request(key=="af"?"/v1/params/lens":"/v1/params/camera","PUT",grField(key)+"="+val);
                info=ricohControls(request("/v1/props"));
            }
        }else if(brand=="canon"){
            info=canonControls(op==CW_ADJUST,key,val);
        }else if(brand=="sony"){
            info=sonyControls(op==CW_ADJUST,key,val);
        }else if(op==CW_ADJUST)fail("此连接不支持调整参数");
        if(op==CW_ADJUST){
            bool match=false;
            for(auto &item:info["controls"])
                if(item["key"]==key && item["value"]==val)match=true;
            if(!match)fail("机身未确认所选档位，请检查机身设置");
        }
        result=info.dump();
    }
    void focusAt(int64_t arg){
        if(brand!="ricoh" || !live)fail("此模式暂不支持点按对焦");
        auto x=arg/1000,y=arg%1000;
        if(x<0 || x>100 || y<0 || y>100)fail("请在取景画面内点按");
        auto res=request("/v1/lens/focus","POST","pos="+to_string(x)+","+to_string(y));
        if(!res.value("focused",false) && !res.value("focusRunning",false))
            fail("未能合焦，请点按画面中央对比清晰的位置");
    }
