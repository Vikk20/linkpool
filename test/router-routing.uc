// Fixture for the optional isolated kernel routing test.
let fs = require('fs'), dir = getenv('LINKPOOL_ROUTING_TEST_DIR');
let cfg={enabled:true,router_failover:true,scope:'lan',lan_devices:['br-lan','br-guest'],balance:'auto',spill_idle:false,learn_upload:false,bulk_conns:4,host:[],exclude_host:[],exclude_dest:[],probe4:['1.1.1.1'],probe6:['2606:4700:4700::1111']};
let wan={name:'wan',main:true,index:0,mark:0,dev:'wan0',dev6:'wan0',addr4:'198.51.100.2',addr6:'2001:db8:1::2',h4:{state:'down'},h6:{state:'down'},wd4:0,wu4:0,wd6:0,wu6:0};
let phone={name:'tether',main:false,index:1,mark:1<<24,table:200,dev:'usb0',addr4:'192.0.2.2',gw4:'192.0.2.1',addr6:'2001:db8:2::2',gw6:'fe80::1',h4:{state:'up'},h6:{state:'up'},wd4:20,wu4:20,wd6:20,wu6:20,mtu4:1400,mtu6:1400};
set_state(cfg,[wan,phone],{'4':{primary:1},'6':{primary:1}});
fs.writefile(dir + '/rules.nft','table inet fw4 {\n'+join('',map(nft_objects(),render))+'}\n');
let cmd='';for(let fam in ['4','6'])for(let r in want_rules(fam).r)cmd+='ip -'+fam+' rule add '+r+'\n';
fs.writefile(dir + '/rules.sh',cmd);return 0;
