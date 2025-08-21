#!/usr/bin/env bash

# Jira Sprint Done Issues Fetcher
# Usage: ./jira-sprint-done.sh [sprint_number]
# If no sprint number provided, fetches current active sprint

set -euo pipefail

# Configuration - Read from environment variables
JIRA_URL="${JIRA_URL}"
JIRA_EMAIL="${JIRA_EMAIL}"
JIRA_TOKEN="${JIRA_TOKEN}"
JIRA_BOARD_ID="${JIRA_BOARD_ID}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Help function
show_help() {
    echo "Usage: $0 [OPTIONS] [SPRINT_NUMBER]"
    echo ""
    echo "Fetch Jira issues with 'Done' status from current or specified sprint"
    echo ""
    echo "OPTIONS:"
    echo "  -h, --help     Show this help message"
    echo "  -b, --board    Board ID (requires JIRA_BOARD_ID env var if not specified)"
    echo "  -q, --quiet    Output only the issue list (no progress messages) for piping"
    echo ""
    echo "ARGUMENTS:"
    echo "  SPRINT_NUMBER  Optional sprint number. If not provided, uses current active sprint"
    echo ""
    echo "ENVIRONMENT VARIABLES:"
    echo "  JIRA_URL       Jira instance URL (required)"
    echo "  JIRA_EMAIL     Your Jira email (required)"
    echo "  JIRA_TOKEN     Your Jira API token (required)"
    echo "  JIRA_BOARD_ID  Board ID (required)"
    echo ""
    echo "Example:"
    echo "  $0              # Current sprint"
    echo "  $0 123          # Sprint number 123"
    echo "  $0 -b 5 123     # Sprint 123 from board 5"
    echo "  $0 -q | xclip   # Copy to clipboard (Linux X11)"
    echo "  $0 -q | wl-copy # Copy to clipboard (Linux Wayland)"
}

# Check dependencies
check_dependencies() {
    local missing_deps=()
    
    command -v curl >/dev/null 2>&1 || missing_deps+=("curl")
    command -v jq >/dev/null 2>&1 || missing_deps+=("jq")
    
    if [ ${#missing_deps[@]} -ne 0 ]; then
        echo -e "${RED}Error: Missing dependencies: ${missing_deps[*]}${NC}" >&2
        echo "On NixOS, you can install them with:" >&2
        echo "  nix-shell -p curl jq" >&2
        echo "Or add them to your system configuration." >&2
        exit 1
    fi
}

# Validate configuration
validate_config() {
    if [ -z "$JIRA_URL" ] || [ -z "$JIRA_EMAIL" ] || [ -z "$JIRA_TOKEN" ] || [ -z "$JIRA_BOARD_ID" ]; then
        echo -e "${RED}Error: Missing required configuration${NC}" >&2
        echo "Please set the following environment variables:" >&2
        echo "  JIRA_URL, JIRA_EMAIL, JIRA_TOKEN, JIRA_BOARD_ID" >&2
        echo "" >&2
        echo "Example:" >&2
        echo "  export JIRA_URL='https://your-domain.atlassian.net'" >&2
        echo "  export JIRA_EMAIL='your-email@example.com'" >&2
        echo "  export JIRA_TOKEN='your-api-token'" >&2
        echo "  export JIRA_BOARD_ID='1'" >&2
        exit 1
    fi
}

# Make authenticated request to Jira API
jira_request() {
    local endpoint="$1"
    local url="${JIRA_URL}/rest/agile/1.0${endpoint}"
    
    curl -s -f \
        -u "${JIRA_EMAIL}:${JIRA_TOKEN}" \
        -H "Accept: application/json" \
        "$url" || {
        echo -e "${RED}Error: Failed to fetch data from Jira API${NC}" >&2
        echo "URL: $url" >&2
        exit 1
    }
}

# Get current active sprint ID
get_current_sprint() {
    local board_id="$1"
    local quiet="$2"
    
    if [ "$quiet" != "true" ]; then
        echo -e "${YELLOW}Fetching current active sprint...${NC}" >&2
    fi
    
    local sprints
    sprints=$(jira_request "/board/${board_id}/sprint?state=active")
    
    local sprint_id
    sprint_id=$(echo "$sprints" | jq -r '.values[0].id // empty')
    
    if [ -z "$sprint_id" ]; then
        echo -e "${RED}Error: No active sprint found for board $board_id${NC}" >&2
        exit 1
    fi
    
    if [ "$quiet" != "true" ]; then
        local sprint_name
        sprint_name=$(echo "$sprints" | jq -r '.values[0].name // "Unknown"')
        echo -e "${GREEN}Found active sprint: $sprint_name (ID: $sprint_id)${NC}" >&2
    fi
    
    echo "$sprint_id"
}

# Get sprint ID by number
get_sprint_by_number() {
    local board_id="$1"
    local sprint_number="$2"
    local quiet="$3"
    
    if [ "$quiet" != "true" ]; then
        echo -e "${YELLOW}Searching for sprint $sprint_number...${NC}" >&2
    fi
    
    local sprints
    sprints=$(jira_request "/board/${board_id}/sprint?maxResults=100")
    
    local sprint_id
    sprint_id=$(echo "$sprints" | jq -r --arg num "$sprint_number" '.values[] | select(.name | test($num)) | .id' | head -n1)
    
    if [ -z "$sprint_id" ]; then
        echo -e "${RED}Error: Sprint containing '$sprint_number' not found${NC}" >&2
        exit 1
    fi
    
    if [ "$quiet" != "true" ]; then
        local sprint_name
        sprint_name=$(echo "$sprints" | jq -r --arg id "$sprint_id" '.values[] | select(.id == ($id | tonumber)) | .name')
        echo -e "${GREEN}Found sprint: $sprint_name (ID: $sprint_id)${NC}" >&2
    fi
    
    echo "$sprint_id"
}

# Fetch and format issues
fetch_done_issues() {
    local board_id="$1"
    local sprint_id="$2"
    local quiet="$3"
    
    if [ "$quiet" != "true" ]; then
        echo -e "${YELLOW}Fetching done issues from sprint $sprint_id on board $board_id...${NC}" >&2
    fi
    
    local issues
    issues=$(jira_request "/board/${board_id}/sprint/${sprint_id}/issue?maxResults=100&fields=summary,assignee,status,parent")
    
    # Filter for "Done" status and group by parent
    local output
    output=$(echo "$issues" | jq -r '
        [.issues[] | select(.fields.status.name == "Done" or .fields.status.name == "Closed" or .fields.status.statusCategory.key == "done")] as $done_issues |
        
        # Group by parent
        ($done_issues | group_by(.fields.parent.fields.summary // "")) as $grouped |
        
        # Process each group
        $grouped[] |
        if .[0].fields.parent then
            # Has parent - show parent title and indented children
            "\n[\(.[0].fields.parent.fields.summary)]",
            (.[] | "* \(.fields.summary) (\(.fields.assignee.displayName // "Unassigned"))")
        else
            # No parent - collect for misc section
            empty
        end,
        
        # Add misc section for items without parent
        if ($grouped | map(select(.[0].fields.parent == null)) | length > 0) then
            "\nMisc:",
            ($grouped | map(select(.[0].fields.parent == null))[] | .[] | "* \(.fields.summary) (\(.fields.assignee.displayName // "Unassigned"))")
        else
            empty
        end
    ')
    
    # Output the formatted list
    echo "$output"
    
    if [ "$quiet" != "true" ]; then
        local count
        count=$(echo "$issues" | jq '[.issues[] | select(.fields.status.name == "Done" or .fields.status.name == "Closed" or .fields.status.statusCategory.key == "done")] | length')
        echo -e "${GREEN}Found $count done issues${NC}" >&2
    fi
}

# Main function
main() {
    local board_id="$JIRA_BOARD_ID"
    local sprint_number=""
    local quiet="false"
    
    # Parse command line arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--help)
                show_help
                exit 0
                ;;
            -b|--board)
                board_id="$2"
                shift 2
                ;;
            -q|--quiet)
                quiet="true"
                shift
                ;;
            -*)
                echo -e "${RED}Unknown option: $1${NC}" >&2
                show_help
                exit 1
                ;;
            *)
                sprint_number="$1"
                shift
                ;;
        esac
    done
    
    # Check dependencies and configuration
    check_dependencies
    validate_config
    
    # Get sprint ID
    local sprint_id
    if [ -n "$sprint_number" ]; then
        sprint_id=$(get_sprint_by_number "$board_id" "$sprint_number" "$quiet")
    else
        sprint_id=$(get_current_sprint "$board_id" "$quiet")
    fi
    
    # Fetch and display issues
    if [ "$quiet" != "true" ]; then
        echo ""
    fi
    fetch_done_issues "$board_id" "$sprint_id" "$quiet"
}

# Run main function if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
