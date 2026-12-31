import {defineConfig} from "vite"

export const APPROVED_SYNTHETIC_TARGETS:Readonly<Record<string,string>>={
  "http://127.0.0.1:3101":"a",
  "http://127.0.0.1:3102":"b",
}

export function approvedProxyTarget(raw:string|undefined):string {
  if(!raw)throw new Error("TAUKEI_API_TARGET is required. Use an approved synthetic target: http://127.0.0.1:3101 for site a or http://127.0.0.1:3102 for site b.")
  let parsed:URL
  try {
    parsed=new URL(raw)
  }catch{
    throw new Error("TAUKEI_API_TARGET is not a valid URL. Use an approved synthetic target: http://127.0.0.1:3101 or http://127.0.0.1:3102.")
  }
  if(parsed.protocol!=="http:"||parsed.username||parsed.password||parsed.pathname!=="/"||parsed.search||parsed.hash)
    throw new Error("Refusing API target. Use an origin-only approved synthetic target: http://127.0.0.1:3101 or http://127.0.0.1:3102.")
  if(!Object.hasOwn(APPROVED_SYNTHETIC_TARGETS,parsed.origin))
    throw new Error("Refusing unapproved API target. Use http://127.0.0.1:3101 for site a or http://127.0.0.1:3102 for site b.")
  return parsed.origin
}

export function approvedInstallationForTarget(target:string):string {
  const installation=APPROVED_SYNTHETIC_TARGETS[target]
  if(!installation)throw new Error("No approved synthetic installation is mapped to that API target.")
  return installation
}

export function validateProxyEnvironment(
  targetRaw:string|undefined,installationRaw:string|undefined,
):{target:string;installation:string} {
  const target=approvedProxyTarget(targetRaw)
  const installation=installationRaw?.trim()
  if(!installation)throw new Error("VITE_TAUKEI_INSTALLATION_ID is required. Set it to the installation approved for the chosen synthetic target.")
  const expected=approvedInstallationForTarget(target)
  if(installation!==expected)
    throw new Error(`Refusing installation for target ${target}. That synthetic target is only approved for installation "${expected}".`)
  return {target,installation}
}

export const SYNTHETIC_TEST_MODE="synthetic-test"
export const SYNTHETIC_TEST_SITE="bakaris-synthetic"
export const SYNTHETIC_TEST_HOST="pos.bakaris-synthetic.test"

export function syntheticBuildDefines(command:string,mode:string,env:NodeJS.ProcessEnv):Record<string,string> {
  const site=env.VITE_TAUKEI_INSTALLATION_ID?.trim()
  const host=env.VITE_TAUKEI_STAFF_HOST?.trim()
  const testRequested=mode===SYNTHETIC_TEST_MODE||env.TAUKEI_TEST_SYNTHETIC_STAFF==="enabled"
  if(testRequested){
    if(command!=="build"||mode!==SYNTHETIC_TEST_MODE||env.TAUKEI_TEST_SYNTHETIC_STAFF!=="enabled"
      ||site!==SYNTHETIC_TEST_SITE||host!==SYNTHETIC_TEST_HOST||env.VITE_TAUKEI_MANAGER_MODE?.trim()!=="read-only")
      throw new Error("Synthetic staff builds require mode synthetic-test, TAUKEI_TEST_SYNTHETIC_STAFF=enabled, installation bakaris-synthetic, host pos.bakaris-synthetic.test and manager mode read-only.")
    return {
      __TAUKEI_TEST_SYNTHETIC_STAFF__:"true",
      __TAUKEI_TEST_SYNTHETIC_SITE__:JSON.stringify(SYNTHETIC_TEST_SITE),
      __TAUKEI_TEST_SYNTHETIC_HOST__:JSON.stringify(SYNTHETIC_TEST_HOST),
    }
  }
  if(site===SYNTHETIC_TEST_SITE||host===SYNTHETIC_TEST_HOST)
    throw new Error("Refusing to build the synthetic staff identity outside the test-only synthetic-test mode.")
  return {
    __TAUKEI_TEST_SYNTHETIC_STAFF__:"false",
    __TAUKEI_TEST_SYNTHETIC_SITE__:'""',
    __TAUKEI_TEST_SYNTHETIC_HOST__:'""',
  }
}

export default defineConfig(({command,mode})=>{
  const define=syntheticBuildDefines(command,mode,process.env)
  const build={define,build:{target:"es2022",rollupOptions:{input:["index.html","kitchen.html","manager.html","station.html","prices.html","shift.html"]}}}
  if(command==="build")return build
  const target=validateProxyEnvironment(process.env.TAUKEI_API_TARGET,process.env.VITE_TAUKEI_INSTALLATION_ID).target
  const proxy={"/api":{target,changeOrigin:true}}
  return {
    server:{host:"127.0.0.1",port:5173,proxy},
    preview:{host:"127.0.0.1",port:4173,proxy},
    ...build,
  }
})
