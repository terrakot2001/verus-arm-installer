# Called with six validated getprop fields, no root or model-name guessing.
terra_device_ok(){
    local sdk=$1 model=$2 vendor_model=$3 device=$4 vendor_device=$5 abi=$6 m
    [[ $sdk == 33 ]] || return 1
    [[ ,$abi, == *,arm64-v8a,* ]] || return 1
    # Custom ROM may report arbitrary marketing model. Device/vendor codename
    # or stock A20e model plus compatible a20e product is required.
    case "$device:$vendor_device" in
      a20e:*|a20eea:*|*:a20e|*:a20eea) ;;
      *) return 1 ;;
    esac
    # Known Samsung model must not contradict a20e. Unknown generic ROM model is allowed by codename.
    for m in "$model" "$vendor_model"; do
        case "$m" in
          SM-A202F|SM-A202F/DS|SM_A202F|SM_A202F_DS|'') ;;
          SM-*|SM_*) return 1 ;;
        esac
    done
    return 0
}
