set -eu
source_file="$SRCROOT/Runner/GeneratedPluginRegistrant.m"
destination="$DERIVED_FILE_DIR/JellumePluginRegistrant.m"
case "$CONFIGURATION" in
    Release*)
        sed -e '/^#if __has_include(<integration_test\//,/^#endif/d' \
            -e '/\[IntegrationTestPlugin registerWithRegistrar:/d' \
            "$source_file" > "$destination"
        ;;
    *) cp "$source_file" "$destination" ;;
esac
