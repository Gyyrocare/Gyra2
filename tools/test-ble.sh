set -eu
tmp=$(mktemp -d)
trap 'rm -f "$tmp/tests"; rmdir "$tmp"' EXIT
swiftc Gyra/Wheel/{BLEProfile,WheelModels,WheelPhotoIndex,WheelProtocols,MoreProtocols}.swift Tests/main.swift -o "$tmp/tests"
"$tmp/tests"

if [ "$(uname -s)" = Darwin ]; then
    swiftc -parse-as-library Gyra/Wheel/{BLEProfile,WheelModels,WheelProtocols,MoreProtocols}.swift Gyra/Services/BatteryModel.swift Tests/BatteryScenarios.swift -o "$tmp/tests"
    "$tmp/tests"
    swiftc Gyra/Model/TripMetrics.swift Gyra/Services/RideMonitor.swift Tests/Trips/main.swift -o "$tmp/tests"
    "$tmp/tests"
fi
