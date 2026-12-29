// Included in Camera. CCAPI may expose one GET for all shooting settings
// and separate, versioned PUT resources. A list of values alone is not write access.
    J canonControls(bool adjust,const string &key,const string &val){
        const string root="/shooting/settings";
        auto read=[&](){
            J info=blank();
            const bool aggregate=api.count(root)!=0;
            J settings=aggregate?request(canon(root)):J::object();
            if(!settings.is_object())fail("无法读取佳能机身的拍摄设置");
            for(const string &name:{string("iso"),string("wb")}){
                const auto suffix=root+"/"+name;
                J state;
                if(aggregate){
                    auto entry=settings.find(name);
                    if(entry==settings.end())continue;
                    state=*entry;
                }else{
                    if(!api.count(suffix))continue;
                    state=request(canon(suffix));
                }
                if(!state.is_object())continue;
                const auto value=valueText(state["value"]);
                if(value.empty())continue;
                const bool writable=api.count(suffix) && canonWritable.count(suffix);
                info["controls"].push_back(option(name,name=="iso"?"ISO":"白平衡",
                    value,writable?state["ability"]:J::array()));
            }
            return info;
        };
        auto info=read();
        if(!adjust)return info;
        requireChoice(info,key,val);
        request(canon(root+"/"+key),"PUT",J{{"value",val}}.dump());
        // A 204 only acknowledges the request. Return the body's actual selection.
        return read();
    }
