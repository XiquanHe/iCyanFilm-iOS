// Sony Camera Remote API 1.0, camera service. Get the current method list
// before each change: starting another shooting mode can turn a setter off.
    static string sonyTitle(const string &id){
        static const map<string,string> names={
            {"AUTO","自动"},{"Auto WB","自动"},{"Daylight","日光"},{"Cloudy","阴天"},
            {"Shade","阴影"},{"Incandescent","白炽灯"},{"Flash","闪光灯"},
            {"Fluorescent: Warm White (-1)","暖白荧光灯"},{"Fluorescent: Cool White (0)","冷白荧光灯"},
            {"Fluorescent: Day White (+1)","昼白荧光灯"},{"Fluorescent: Daylight (+2)","日光荧光灯"},
            {"Color Temperature","色温"},{"Custom","自定义"},{"Custom 1","自定义 1"},
            {"Custom 2","自定义 2"},{"Custom 3","自定义 3"}
        };
        if(id.rfind("K:",0)==0)return id.substr(2)+" K";
        auto it=names.find(id);
        return it==names.end()?id:it->second;
    }
    J sonyControls(bool adjust,const string &key,const string &val){
        auto read=[&](const string &name){return rpc(name,J::array(),"camera","1.0",true);};
        J info=blank();
        auto apiList=read("getAvailableApiList");
        set<string> methods;
        if(!apiList.empty() && apiList[0].is_array())
            for(const auto &name:apiList[0])if(name.is_string())methods.insert(name.get<string>());
        J writeArgs=J::array();
        string writeMethod;
        for(bool wb:{false,true}){
            const string suffix=wb?"WhiteBalance":"IsoSpeedRate";
            const string idKey=wb?"wb":"iso";
            const string setter="set"+suffix,getter="get"+suffix,query="getAvailable"+suffix;
            J resultSet=methods.count(query)?read(query):J::array();
            if(resultSet.empty() && methods.count(getter))resultSet=read(getter);
            if(resultSet.empty())continue;
            auto current=wb?field(resultSet[0],"whiteBalanceMode"):valueText(resultSet[0]);
            if(current.empty() || current.size()>=96)continue;
            if(wb && current=="Color Temperature"){
                auto temp=resultSet[0].find("colorTemperature");
                if(temp!=resultSet[0].end() && temp->is_number_integer() && *temp>0 && *temp<=99999)
                    current="K:"+temp->dump();
            }
            J values=J::array();
            auto add=[&](const string &id,const J &args){
                if(id.empty() || id.size()>=96 || values.size()>=1024)return;
                values.push_back(id);
                if(adjust && key==idKey && val==id){
                    writeMethod=setter;
                    writeArgs=args;
                }
            };
            if(methods.count(setter) && methods.count(query) && resultSet.size()>1 &&
               resultSet[1].is_array() && resultSet[1].size()<=1024){
                for(const auto &entry:resultSet[1]){
                    if(!wb){
                        if(entry.is_string())add(entry.get<string>(),J::array({entry}));
                        continue;
                    }
                    auto mode=field(entry,"whiteBalanceMode");
                    if(mode!="Color Temperature"){
                        if(mode.rfind("K:",0)!=0)add(mode,J::array({mode,false,-1}));
                        continue;
                    }
                    // Color temperature range is [maximum, minimum, step].
                    auto range=entry.find("colorTemperatureRange");
                    if(range==entry.end() || !range->is_array() || range->size()!=3 ||
                       !all_of(range->begin(),range->end(),[](const J &v){
                           return v.is_number_integer() && v>0 && v<=99999;
                       }))continue;
                    int hi=(*range)[0].get<int>(),lo=(*range)[1].get<int>(),step=(*range)[2].get<int>();
                    if(lo>hi || (hi-lo)/step>=512)continue;
                    for(int k=lo;k<=hi;k+=step)add("K:"+to_string(k),J::array({mode,true,k}));
                }
            }
            J item=option(idKey,wb?"白平衡":"ISO",current,values);
            item["title"]=sonyTitle(current);
            for(auto &entry:item["choices"])entry["title"]=sonyTitle(field(entry,"id"));
            info["controls"].push_back(std::move(item));
        }
        if(!adjust)return info;
        requireChoice(info,key,val);
        if(writeMethod.empty())fail("机身当前不支持此设置");
        auto ack=rpc(writeMethod,writeArgs);
        if(ack.empty() || ack[0]!=0)fail("索尼相机未接受此设置");
        // Acknowledgement can precede the state change. Retry reads only.
        for(int attempt=0;attempt<3;++attempt){
            if(attempt)this_thread::sleep_for(chrono::milliseconds(140));
            check();
            info=sonyControls(false,"","");
            for(const auto &item:info["controls"])
                if(field(item,"key")==key && field(item,"value")==val)return info;
        }
        return info;
    }
