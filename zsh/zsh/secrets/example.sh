# 示例文件：只示范格式，不要在这里填真值，也不要 export 真实服务用的变量名。
#
# 原因：`load_secrets A` 按字母序 source，example.sh 排在最后，
# 若它 export 了同名变量（如 DEEPSEEK_API_KEY），占位值会覆盖前面真 key。
#
# 用法：复制本文件为 <服务名>.sh，再按下面的格式写真实变量名。
# export DEEPSEEK_API_KEY="sk-..."
export SAMPLE_API_KEY="sk-key"
