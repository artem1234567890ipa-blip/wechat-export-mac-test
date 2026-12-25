for a in ~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/*/msg; do
  for k in file video; do
    [ -d "$a/$k" ] && mkdir -p ~/wechat-fayly/"$(basename "$(dirname "$a")")" && cp -Rn "$a/$k" ~/wechat-fayly/"$(basename "$(dirname "$a")")"/
  done
done
