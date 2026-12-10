#!/bin/bash
#==============================================================================
# Print banner
#==============================================================================

print_banner() {
    # SERVICE_TYPE is set by the apache image (apache-fpm) only
    local service_name="${SERVICE_TYPE:-$YII2_FLAVOR}"
    local build="${BUILD_TYPE:-dev}"
    local php
    php="$(php -n -r 'echo PHP_VERSION;' 2>/dev/null || echo unknown)"
    echo -e "${GREEN:-}═══════════════════════════════════════════════════════════════${NC:-}" >&2
    echo -e "${GREEN:-}║${NC:-}  ${CYAN:-}Yii2 Docker Container (${service_name^^})${NC:-}" >&2
    echo -e "${GREEN:-}║${NC:-}  ${YELLOW:-}Build:${NC:-} ${build^^} | ${YELLOW:-}PHP:${NC:-} ${php} | ${YELLOW:-}User:${NC:-} $(current_user_label)" >&2
    echo -e "${GREEN:-}║${NC:-}  ${YELLOW:-}Environment:${NC:-} ${YII_ENV:-production} | ${YELLOW:-}Debug:${NC:-} ${YII_DEBUG:-false}" >&2
    echo -e "${GREEN:-}═══════════════════════════════════════════════════════════════${NC:-}" >&2
}
