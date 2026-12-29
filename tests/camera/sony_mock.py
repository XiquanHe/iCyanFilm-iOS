"""Camera Remote API 1.0 camera service responses for settings tests."""
def sony_reply(method,params,state):
    names=["getIsoSpeedRate","getWhiteBalance"]
    if not state.get("basic"):
        names.extend(["getAvailableIsoSpeedRate","getAvailableWhiteBalance"])
    if not state.get("readonly"):
        names.extend(["setIsoSpeedRate","setWhiteBalance"])
    if method=="getAvailableApiList":
        return [names]
    if method not in names:
        return None
    iso=["AUTO","100","200","400","800"]
    wb=["Auto WB","Daylight","Cloudy","Shade"]
    lo,hi,step=2500,9900,100
    if method=="setIsoSpeedRate":
        if len(params)!=1 or params[0] not in iso:
            return None
        state["iso"]=params[0]
        return [0]
    if method=="setWhiteBalance":
        if len(params)!=3:
            return None
        mode,enabled,temp=params
        if mode=="Color Temperature":
            if enabled is not True or type(temp) is not int or temp not in range(lo,hi+1,step):
                return None
        elif mode not in wb or enabled is not False or temp!=-1:
            return None
        state["wb"]=mode
        state["temperature"]=temp
        return [0]
    if method in ("getIsoSpeedRate","getAvailableIsoSpeedRate"):
        current=state.get("iso","AUTO")
        return [current,iso] if method=="getAvailableIsoSpeedRate" else [current]
    current={"whiteBalanceMode":state.get("wb","Auto WB"),"colorTemperature":state.get("temperature",-1)}
    if method=="getWhiteBalance":
        return [current]
    options=[{"whiteBalanceMode":s,"colorTemperatureRange":[]} for s in wb]
    options.append({"whiteBalanceMode":"Color Temperature","colorTemperatureRange":[hi,lo,step]})
    return [current,options]
