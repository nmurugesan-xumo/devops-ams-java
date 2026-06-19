#!/bin/bash
# Port forwarding to feeds.xumo.com:443 via Bastion host

# Define colors
RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
CYAN="\033[0;36m"
NC="\033[0m" # No Color

PORT=58443
REMOTE_HOST="feeds.xumo.com"
REMOTE_PORT=443
BASTION="feeds-bastion.xumo.com"
echo ""
echo -e "${BLUE}Checking for existing SSH tunnel on port ${YELLOW}$PORT${NC}..."
echo ""
# Find existing SSH tunnel with the matching port
PIDS=$(pgrep -f "ssh.*-L$PORT:$REMOTE_HOST:$REMOTE_PORT")
echo ""
if [ -n "$PIDS" ]; then
    echo -e "${YELLOW}Existing SSH tunnel(s) found on port ${PORT}. Killing...${NC}"
    echo ""
    echo "$PIDS" | xargs kill -9
    echo ""
    echo -e "${RED}All existing Old tunnel(s) terminated.${NC}"
    echo ""
else
    echo -e "${GREEN}No existing tunnel found on port $PORT.${NC}"
fi

echo -e "${CYAN}Starting port forwarding to ${YELLOW}feeds.xumo.com:443${CYAN} through Bastion...${NC}"
jump $BASTION -- -L$PORT:$REMOTE_HOST:$REMOTE_PORT -N -q -f

if [ $? -eq 0 ]; then
    echo -e "${GREEN}Port forwarding started successfully!${NC}"
    echo ""
    echo -e "${BLUE}You can now access: ${YELLOW}https://feeds-internal.xumo.com:$PORT${NC}"
    echo ""
    echo -e "${YELLOW}This tunnel will remain active for 8 hours, then it will be automatically closed.${NC}"
    echo ""

    (
            sleep 28800
            echo -e "${CYAN}8 hours elapsed. Terminating SSH tunnel(s) on port ${PORT}...${NC}"
            PIDS=$(pgrep -f "ssh.*-L$PORT:$REMOTE_HOST:$REMOTE_PORT")
            if [ -n "$PIDS" ]; then
                echo "$PIDS" | xargs kill -9
                echo -e "${RED}SSH tunnel(s) terminated after 8 hours.${NC}"
            else
                echo -e "${GREEN}No active tunnel found to terminate.${NC}"
            fi
        ) &

else
    echo -e "${RED}Failed to start port forwarding.${NC}"
    exit 1
fi

#NOTE:
 ## when you've issue while ssh'ing
 #smoham635@feeds-bastion.xumo.com: Permission denied (publickey).########
 ## you should commented out first block of lines under /etc/ssh/sshd_config
